import Flutter
import Foundation
import NetworkExtension

/// Flutter MethodChannel host (`rentgen/ios_vpn`) coordinating the iOS
/// `NEPacketTunnelProvider` VPN extension and in-process `LibXray` probes.
///
/// When the NetworkExtension entitlement is unavailable (for example, in
/// wildcard-resigned cloud test runs or unsigned local builds), `start`
/// automatically falls back to running `LibXray` in-process in local
/// SOCKS/HTTP proxy mode so Xray core startup, telemetry, exit IP lookup,
/// and latency checks still function end-to-end.
final class IosVpnBridge {
    static let channelName = "rentgen/ios_vpn"

    private enum ActiveMode {
        case none
        case vpn
        case localProxy
    }

    private let workQueue = DispatchQueue(label: "dev.rentgen.rentgen.ios_vpn", qos: .userInitiated)
    private let logCursor = LogFileCursor()
    private var channel: FlutterMethodChannel?

    private var activeMode: ActiveMode = .none
    private var localProxyRunning = false
    private var lastError: String?
    private var activeManager: NETunnelProviderManager?

    func register(with messenger: FlutterBinaryMessenger) {
        let ch = FlutterMethodChannel(name: Self.channelName, binaryMessenger: messenger)
        ch.setMethodCallHandler { [weak self] call, result in
            self?.handle(call, result: result)
        }
        channel = ch
    }

    private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "xrayVersion":
            workQueue.async {
                let resp = LibXrayBridge.invoke(method: "xrayVersion")
                let data = resp["data"] as? [String: Any]
                let version = (data?["version"] as? String) ?? (resp["version"] as? String) ?? ""
                DispatchQueue.main.async {
                    result(version.isEmpty ? nil : version)
                }
            }

        case "pingBatch":
            let args = (call.arguments as? [String: Any]) ?? [:]
            let configs = (args["configs"] as? [[String: Any]]) ?? []
            let url = (args["url"] as? String) ?? "http://cp.cloudflare.com/generate_204"
            let timeout = (args["timeout"] as? Int) ?? 8
            workQueue.async {
                let geoDir = LibXrayBridge.ensureGeoAssets()
                var preparedItems: [[String: Any]] = []
                for item in configs {
                    guard let raw = item["xrayJson"] as? String,
                          let data = raw.data(using: .utf8),
                          var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                    else { continue }
                    var env = (root["env"] as? [String: Any]) ?? [:]
                    env["xray.location.asset"] = geoDir.path
                    env["xray.location.cert"] = geoDir.path
                    root["env"] = env
                    guard let outData = try? JSONSerialization.data(withJSONObject: root),
                          let outStr = String(data: outData, encoding: .utf8)
                    else { continue }
                    var entry: [String: Any] = ["xrayJson": outStr]
                    if let tag = item["outboundTag"] as? String, !tag.isEmpty {
                        entry["outboundTag"] = tag
                    }
                    preparedItems.append(entry)
                }
                let req: [String: Any] = [
                    "apiVersion": LibXrayBridge.apiVersion,
                    "method": "pingBatch",
                    "payload": [
                        "configs": preparedItems,
                        "url": url,
                        "timeout": timeout,
                        "warm": false,
                    ],
                ]
                guard let reqData = try? JSONSerialization.data(withJSONObject: req),
                      let reqStr = String(data: reqData, encoding: .utf8)
                else {
                    DispatchQueue.main.async {
                        result(FlutterError(code: "PING_ERROR", message: "Failed to encode pingBatch", details: nil))
                    }
                    return
                }
                let rawResp = LibXrayBridge.invokeRaw(requestJson: reqStr)
                DispatchQueue.main.async {
                    result(rawResp)
                }
            }

        case "logs":
            workQueue.async {
                let chunk = self.logCursor.readNew(from: LibXrayBridge.logFileURL())
                DispatchQueue.main.async {
                    result(chunk)
                }
            }

        case "status":
            queryStatus(result: result)

        case "start":
            let args = (call.arguments as? [String: Any]) ?? [:]
            guard let config = args["config"] as? String, !config.isEmpty else {
                result(FlutterError(code: "BAD_ARGS", message: "Missing Xray config", details: nil))
                return
            }
            let serverName = (args["serverName"] as? String) ?? "Rentgen"
            startTunnelOrFallback(config: config, serverName: serverName, result: result)

        case "stop":
            stopAll(result: result)

        case "dynamicColors", "syncWidgetState", "consumeWidgetEvent":
            result(nil)

        default:
            result(FlutterMethodNotImplemented)
        }
    }

    private func queryStatus(result: @escaping FlutterResult) {
        if activeMode == .localProxy {
            workQueue.async {
                let resp = LibXrayBridge.invoke(method: "getXrayState")
                let data = resp["data"] as? [String: Any]
                let running = (data?["running"] as? Bool) ?? self.localProxyRunning
                self.localProxyRunning = running
                if !running {
                    self.activeMode = .none
                }
                DispatchQueue.main.async {
                    result([
                        "running": running,
                        "starting": false,
                        "error": self.lastError as Any,
                        "mode": "proxy",
                    ])
                }
            }
            return
        }

        NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, _ in
            guard let self = self else { return }
            let mgr = managers?.first(where: {
                ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier
                    == LibXrayBridge.tunnelBundleId
            }) ?? self.activeManager
            let st = mgr?.connection.status ?? .disconnected
            let running = (st == .connected)
            let starting = (st == .connecting || st == .reasserting)
            if running || starting {
                self.activeMode = .vpn
                self.activeManager = mgr
            } else if self.activeMode == .vpn {
                self.activeMode = .none
            }
            DispatchQueue.main.async {
                result([
                    "running": running,
                    "starting": starting,
                    "error": self.lastError as Any,
                    "mode": "vpn",
                ])
            }
        }
    }

    private func startTunnelOrFallback(
        config: String,
        serverName: String,
        result: @escaping FlutterResult
    ) {
        lastError = nil
        logCursor.reset()
        LibXrayBridge.resetLogFile()
        _ = LibXrayBridge.ensureGeoAssets()
        try? config.write(to: LibXrayBridge.activeConfigURL(), atomically: true, encoding: .utf8)

        // Check whether the embedded PacketTunnel.appex exists inside this bundle.
        let appexURL = Bundle.main.builtInPlugInsURL?.appendingPathComponent("PacketTunnel.appex")
        let hasAppex = appexURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        if !hasAppex {
            LibXrayBridge.appendLog("[vpn] PacketTunnel.appex not bundled; starting Xray in local proxy mode")
            startLocalProxyFallback(config: config, result: result)
            return
        }

        NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, loadError in
            guard let self = self else { return }
            if let loadError = loadError {
                LibXrayBridge.appendLog("[vpn] NetworkExtension unavailable (\(loadError.localizedDescription)); falling back to local proxy mode")
                self.startLocalProxyFallback(config: config, result: result)
                return
            }

            let manager = managers?.first(where: {
                ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier
                    == LibXrayBridge.tunnelBundleId
            }) ?? NETunnelProviderManager()

            let proto = (manager.protocolConfiguration as? NETunnelProviderProtocol) ?? NETunnelProviderProtocol()
            proto.providerBundleIdentifier = LibXrayBridge.tunnelBundleId
            proto.serverAddress = serverName.isEmpty ? "Rentgen" : serverName
            proto.providerConfiguration = ["config": config]
            manager.protocolConfiguration = proto
            manager.localizedDescription = "Rentgen"
            manager.isEnabled = true

            manager.saveToPreferences { saveError in
                if let saveError = saveError {
                    let nsErr = saveError as NSError
                    // Permission denied / missing NetworkExtension entitlement -> fallback cleanly.
                    if nsErr.domain == NEVPNErrorDomain &&
                        (nsErr.code == NEVPNError.configurationReadWriteFailed.rawValue
                            || nsErr.code == NEVPNError.configurationInvalid.rawValue)
                    {
                        LibXrayBridge.appendLog("[vpn] VPN profile entitlement unavailable (\(saveError.localizedDescription)); falling back to local proxy mode")
                        self.startLocalProxyFallback(config: config, result: result)
                        return
                    }
                    self.lastError = saveError.localizedDescription
                    DispatchQueue.main.async {
                        result(FlutterError(code: "VPN_SAVE_ERROR", message: saveError.localizedDescription, details: nil))
                    }
                    return
                }

                manager.loadFromPreferences { reloadError in
                    if let reloadError = reloadError {
                        self.lastError = reloadError.localizedDescription
                        DispatchQueue.main.async {
                            result(FlutterError(code: "VPN_LOAD_ERROR", message: reloadError.localizedDescription, details: nil))
                        }
                        return
                    }

                    do {
                        self.activeManager = manager
                        self.activeMode = .vpn
                        try manager.connection.startVPNTunnel(options: ["config": config as NSString])
                        self.waitForTunnelConnected(manager: manager, result: result)
                    } catch {
                        self.activeMode = .none
                        self.lastError = error.localizedDescription
                        DispatchQueue.main.async {
                            result(FlutterError(code: "VPN_START_ERROR", message: error.localizedDescription, details: nil))
                        }
                    }
                }
            }
        }
    }

    private func waitForTunnelConnected(
        manager: NETunnelProviderManager,
        result: @escaping FlutterResult
    ) {
        let deadline = Date().addingTimeInterval(12)
        func poll() {
            let st = manager.connection.status
            if st == .connected {
                result(nil)
                return
            }
            if st == .invalid || (st == .disconnected && Date() > deadline.addingTimeInterval(-10.5)) {
                let msg = "iOS VPN tunnel failed to connect"
                self.lastError = msg
                self.activeMode = .none
                result(FlutterError(code: "VPN_START_ERROR", message: msg, details: nil))
                return
            }
            if Date() >= deadline {
                // Return without throwing if still connecting; Dart status poller continues.
                result(nil)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                poll()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            poll()
        }
    }

    private func startLocalProxyFallback(
        config: String,
        result: @escaping FlutterResult
    ) {
        workQueue.async {
            _ = LibXrayBridge.invoke(method: "stopXray")
            let geoDir = LibXrayBridge.ensureGeoAssets()
            let logFile = LibXrayBridge.logFileURL()
            do {
                let prepared = try LibXrayBridge.prepareXrayConfig(
                    rawJson: config,
                    geoDir: geoDir,
                    logFile: logFile,
                    tunFd: nil,
                    stripTun: true
                )
                let resp = LibXrayBridge.invoke(
                    method: "runXray",
                    payload: ["xrayJson": prepared]
                )
                if resp["success"] as? Bool == true {
                    self.activeMode = .localProxy
                    self.localProxyRunning = true
                    LibXrayBridge.appendLog("[vpn] Xray running in local SOCKS/HTTP proxy mode (sign with NetworkExtension entitlement for system-wide VPN)")
                    DispatchQueue.main.async { result(nil) }
                } else {
                    let msg = (resp["error"] as? String) ?? "libXray runXray failed"
                    self.lastError = msg
                    self.activeMode = .none
                    self.localProxyRunning = false
                    DispatchQueue.main.async {
                        result(FlutterError(code: "XRAY_START_ERROR", message: msg, details: nil))
                    }
                }
            } catch {
                self.lastError = error.localizedDescription
                self.activeMode = .none
                self.localProxyRunning = false
                DispatchQueue.main.async {
                    result(FlutterError(code: "CONFIG_ERROR", message: error.localizedDescription, details: nil))
                }
            }
        }
    }

    private func stopAll(result: @escaping FlutterResult) {
        let mode = activeMode
        activeMode = .none
        localProxyRunning = false
        if mode == .vpn, let mgr = activeManager {
            mgr.connection.stopVPNTunnel()
        }
        workQueue.async {
            _ = LibXrayBridge.invoke(method: "stopXray")
            DispatchQueue.main.async { result(nil) }
        }
    }
}
