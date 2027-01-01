import Foundation
import LibXray

/// Shared native helper compiled into both `Runner` and `PacketTunnel`.
/// Wraps `LibXray.xcframework`'s `CGoInvoke` / `CGoFree` ABI (apiVersion 3)
/// and manages shared App Group storage, geo assets, and incremental log reading.
final class LibXrayBridge {
    static let appGroupId = "group.dev.rentgen.rentgen"
    static let tunnelBundleId = "dev.rentgen.rentgen.PacketTunnel"
    static let apiVersion = 3

    private static let invokeLock = NSLock()

    /// Invokes a `libXray` JSON RPC method and returns the decoded JSON dictionary.
    static func invoke(method: String, payload: [String: Any]? = nil) -> [String: Any] {
        var req: [String: Any] = [
            "apiVersion": apiVersion,
            "method": method,
        ]
        if let payload = payload {
            req["payload"] = payload
        }
        guard let reqData = try? JSONSerialization.data(withJSONObject: req),
              let reqStr = String(data: reqData, encoding: .utf8)
        else {
            return ["success": false, "error": "Failed to encode libXray request"]
        }

        let rawResponse = invokeRaw(requestJson: reqStr)
        guard let respData = rawResponse.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: respData) as? [String: Any]
        else {
            return ["success": false, "error": "Invalid JSON from libXray: \(rawResponse)"]
        }
        return obj
    }

    /// Invokes `CGoInvoke` and returns the raw JSON envelope string.
    static func invokeRaw(requestJson: String) -> String {
        invokeLock.lock()
        defer { invokeLock.unlock() }

        guard let cReq = strdup(requestJson) else {
            return #"{"success":false,"error":"Out of memory allocating request"}"#
        }
        defer { free(cReq) }

        guard let cResp = CGoInvoke(cReq) else {
            return #"{"success":false,"error":"Null response from CGoInvoke"}"#
        }
        defer { CGoFree(cResp) }

        return String(cString: cResp)
    }

    /// Returns the shared App Group container directory when entitled, or falls
    /// back to the app's Documents directory when running unsigned / resigned.
    static func sharedDataDirectory() -> URL {
        let fm = FileManager.default
        let base: URL
        if let group = fm.containerURL(forSecurityApplicationGroupIdentifier: appGroupId) {
            base = group.appendingPathComponent("rentgen", isDirectory: true)
        } else {
            let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            base = docs.appendingPathComponent("rentgen-vpn", isDirectory: true)
        }
        try? fm.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    static func activeConfigURL() -> URL {
        sharedDataDirectory().appendingPathComponent("active_config.json")
    }

    static func logFileURL() -> URL {
        sharedDataDirectory().appendingPathComponent("xray.log")
    }

    /// Copies bundled `geoip.dat` and `geosite.dat` into the shared directory
    /// so both the host app (pings) and PacketTunnel extension can read them.
    static func ensureGeoAssets(bundle: Bundle = .main) -> URL {
        let fm = FileManager.default
        let geoDir = sharedDataDirectory().appendingPathComponent("geo", isDirectory: true)
        try? fm.createDirectory(at: geoDir, withIntermediateDirectories: true)

        for name in ["geoip.dat", "geosite.dat"] {
            let stem = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension
            let dest = geoDir.appendingPathComponent(name)

            let src = bundle.url(forResource: stem, withExtension: ext, subdirectory: "GeoAssets")
                ?? bundle.url(forResource: stem, withExtension: ext)
            guard let sourceURL = src else { continue }

            let srcSize = (try? fm.attributesOfItem(atPath: sourceURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            let dstSize = (try? fm.attributesOfItem(atPath: dest.path)[.size] as? NSNumber)?.int64Value ?? -1
            if dstSize != srcSize || srcSize <= 0 {
                try? fm.removeItem(at: dest)
                try? fm.copyItem(at: sourceURL, to: dest)
            }
        }
        return geoDir
    }

    /// Injects Xray `env` paths (`xray.location.asset`, `xray.location.cert`,
    /// optional `xray.tun.fd`) and configures log file paths.
    static func prepareXrayConfig(
        rawJson: String,
        geoDir: URL,
        logFile: URL,
        tunFd: Int32?,
        stripTun: Bool
    ) throws -> String {
        guard let data = rawJson.data(using: .utf8),
              var root = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            throw NSError(
                domain: "dev.rentgen.rentgen",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Invalid Xray JSON configuration"]
            )
        }

        var env = (root["env"] as? [String: Any]) ?? [:]
        env["xray.location.asset"] = geoDir.path
        env["xray.location.cert"] = geoDir.path
        if let fd = tunFd {
            env["xray.tun.fd"] = String(fd)
        } else {
            env.removeValue(forKey: "xray.tun.fd")
        }
        root["env"] = env

        if stripTun, let inbounds = root["inbounds"] as? [[String: Any]] {
            root["inbounds"] = inbounds.filter { ($0["protocol"] as? String) != "tun" }
        }

        var log = (root["log"] as? [String: Any]) ?? [:]
        let level = (log["loglevel"] as? String) ?? "warning"
        if level != "none" {
            log["error"] = logFile.path
            log["access"] = logFile.path
            log["loglevel"] = level
        }
        root["log"] = log

        let out = try JSONSerialization.data(withJSONObject: root)
        guard let result = String(data: out, encoding: .utf8) else {
            throw NSError(
                domain: "dev.rentgen.rentgen",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Failed to serialize Xray JSON"]
            )
        }
        return result
    }

    /// Resets the shared Xray log file at the start of a new session.
    static func resetLogFile() {
        let url = logFileURL()
        try? Data().write(to: url, options: .atomic)
    }

    /// Appends a diagnostic line to the shared log file.
    static func appendLog(_ line: String) {
        let url = logFileURL()
        guard let data = (line + "\n").data(using: .utf8) else { return }
        if !FileManager.default.fileExists(atPath: url.path) {
            try? data.write(to: url, options: .atomic)
            return
        }
        if let fh = try? FileHandle(forWritingTo: url) {
            defer { try? fh.close() }
            _ = try? fh.seekToEnd()
            try? fh.write(contentsOf: data)
        }
    }
}

/// Reads newly appended chunks from the shared Xray log file.
final class LogFileCursor {
    private let lock = NSLock()
    private var offset: UInt64 = 0

    func reset() {
        lock.lock()
        offset = 0
        lock.unlock()
    }

    func readNew(from url: URL, maxBytes: Int = 65536) -> String {
        lock.lock()
        defer { lock.unlock() }

        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path),
              let attrs = try? fm.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.uint64Value
        else {
            return ""
        }
        if size < offset {
            offset = 0
        }
        if size == offset {
            return ""
        }
        guard let fh = try? FileHandle(forReadingFrom: url) else {
            return ""
        }
        defer { try? fh.close() }
        do {
            try fh.seek(toOffset: offset)
            let toRead = Int(min(size - offset, UInt64(maxBytes)))
            let data = try fh.read(upToCount: toRead) ?? Data()
            offset += UInt64(data.count)
            return String(data: data, encoding: .utf8) ?? ""
        } catch {
            return ""
        }
    }
}
