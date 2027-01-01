import Foundation
import NetworkExtension

/// System-wide iOS VPN Packet Tunnel Provider backed by embedded `LibXray`.
final class PacketTunnelProvider: NEPacketTunnelProvider {
    private let workQueue = DispatchQueue(label: "dev.rentgen.rentgen.tunnel", qos: .userInitiated)
    private var lastError: String?

    override func startTunnel(
        options: [String: NSObject]?,
        completionHandler: @escaping (Error?) -> Void
    ) {
        lastError = nil

        let providerCfg = (protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration
        let rawConfig: String? =
            (options?["config"] as? String)
            ?? (providerCfg?["config"] as? String)
            ?? (try? String(contentsOf: LibXrayBridge.activeConfigURL(), encoding: .utf8))

        guard let configJson = rawConfig, !configJson.isEmpty else {
            let err = makeError("Missing Xray configuration for PacketTunnel")
            lastError = err.localizedDescription
            completionHandler(err)
            return
        }

        let settings = buildNetworkSettings()
        setTunnelNetworkSettings(settings) { [weak self] settingsError in
            guard let self = self else { return }
            if let settingsError = settingsError {
                self.lastError = settingsError.localizedDescription
                LibXrayBridge.appendLog("[vpn] setTunnelNetworkSettings failed: \(settingsError.localizedDescription)")
                completionHandler(settingsError)
                return
            }

            self.workQueue.async {
                guard let tunFd = self.resolveTunnelFileDescriptor() else {
                    let err = self.makeError("Could not acquire iOS utun file descriptor from packetFlow")
                    self.lastError = err.localizedDescription
                    LibXrayBridge.appendLog("[vpn] \(err.localizedDescription)")
                    completionHandler(err)
                    return
                }

                let geoDir = LibXrayBridge.ensureGeoAssets()
                let logFile = LibXrayBridge.logFileURL()
                do {
                    let prepared = try LibXrayBridge.prepareXrayConfig(
                        rawJson: configJson,
                        geoDir: geoDir,
                        logFile: logFile,
                        tunFd: tunFd,
                        stripTun: false
                    )
                    let resp = LibXrayBridge.invoke(
                        method: "runXray",
                        payload: ["xrayJson": prepared]
                    )
                    if resp["success"] as? Bool == true {
                        LibXrayBridge.appendLog("[vpn] iOS PacketTunnel started (utun fd=\(tunFd))")
                        completionHandler(nil)
                    } else {
                        let msg = (resp["error"] as? String) ?? "libXray runXray failed"
                        let err = self.makeError(msg)
                        self.lastError = msg
                        LibXrayBridge.appendLog("[vpn] runXray error: \(msg)")
                        completionHandler(err)
                    }
                } catch {
                    self.lastError = error.localizedDescription
                    LibXrayBridge.appendLog("[vpn] config error: \(error.localizedDescription)")
                    completionHandler(error)
                }
            }
        }
    }

    override func stopTunnel(
        with reason: NEProviderStopReason,
        completionHandler: @escaping () -> Void
    ) {
        workQueue.async {
            _ = LibXrayBridge.invoke(method: "stopXray")
            LibXrayBridge.appendLog("[vpn] iOS PacketTunnel stopped (reason=\(reason.rawValue))")
            completionHandler()
        }
    }

    override func handleAppMessage(
        _ messageData: Data,
        completionHandler: ((Data?) -> Void)?
    ) {
        guard let completionHandler = completionHandler else { return }
        let msg = String(data: messageData, encoding: .utf8) ?? ""
        if msg == "status" {
            let state = LibXrayBridge.invoke(method: "getXrayState")
            let dataObj = state["data"] as? [String: Any]
            let running = dataObj?["running"] as? Bool ?? false
            var reply: [String: Any] = ["running": running]
            if let err = lastError {
                reply["error"] = err
            }
            completionHandler(try? JSONSerialization.data(withJSONObject: reply))
        } else {
            completionHandler(nil)
        }
    }

    private func buildNetworkSettings() -> NEPacketTunnelNetworkSettings {
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
        settings.mtu = 1500

        let ipv4 = NEIPv4Settings(addresses: ["172.19.0.1"], subnetMasks: ["255.255.255.252"])
        ipv4.includedRoutes = [NEIPv4Route.default()]
        ipv4.excludedRoutes = [
            NEIPv4Route(destinationAddress: "127.0.0.0", subnetMask: "255.0.0.0"),
            NEIPv4Route(destinationAddress: "10.0.0.0", subnetMask: "255.0.0.0"),
            NEIPv4Route(destinationAddress: "172.16.0.0", subnetMask: "255.240.0.0"),
            NEIPv4Route(destinationAddress: "192.168.0.0", subnetMask: "255.255.0.0"),
        ]
        settings.ipv4Settings = ipv4

        let dns = NEDNSSettings(servers: ["172.19.0.2"])
        dns.matchDomains = [""]
        settings.dnsSettings = dns
        return settings
    }

    /// Resolves the kernel `utun` file descriptor owned by `NEPacketTunnelFlow`.
    private func resolveTunnelFileDescriptor() -> Int32? {
        if let fd = (packetFlow.value(forKeyPath: "socket.fileDescriptor") as? NSNumber)?.int32Value,
           fd >= 0
        {
            return fd
        }

        // Fallback: scan open descriptors for a UTUN control socket
        // (SYSPROTO_CONTROL = 2, UTUN_OPT_IFNAME = 2).
        var buf = [CChar](repeating: 0, count: Int(IFNAMSIZ))
        for fd: Int32 in 0..<1024 {
            var len = socklen_t(buf.count)
            if getsockopt(fd, 2, 2, &buf, &len) == 0 {
                let name = String(cString: buf)
                if name.hasPrefix("utun") {
                    return fd
                }
            }
        }
        return nil
    }

    private func makeError(_ message: String) -> NSError {
        NSError(
            domain: "dev.rentgen.rentgen.PacketTunnel",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }
}
