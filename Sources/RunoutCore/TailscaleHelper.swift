import Darwin
import Foundation

public struct TailscaleStatus: Sendable, Equatable {
    public var installed: Bool
    public var online: Bool
    public var dnsName: String?
    public var hostName: String?
    public var serveConfigured: Bool
    public var serveURL: String?
    public var error: String?

    public init(installed: Bool = false, online: Bool = false, dnsName: String? = nil,
                hostName: String? = nil, serveConfigured: Bool = false,
                serveURL: String? = nil, error: String? = nil) {
        self.installed = installed
        self.online = online
        self.dnsName = dnsName
        self.hostName = hostName
        self.serveConfigured = serveConfigured
        self.serveURL = serveURL
        self.error = error
    }
}

public enum TailscaleHelper {
    public static let cliCandidates = [
        "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
        "/opt/homebrew/bin/tailscale",
        "/usr/local/bin/tailscale",
        "/usr/bin/tailscale",
    ]

    public static func locateCLI(fileManager: FileManager = .default) -> String? {
        cliCandidates.first { fileManager.isExecutableFile(atPath: $0) }
    }

    public static func currentHostName() -> String {
        if let local = Host.current().localizedName, !local.isEmpty {
            return local
        }
        return ProcessInfo.processInfo.hostName
    }

    public static func detectStatus(localPort: UInt16, httpsPort: UInt16) async -> TailscaleStatus {
        guard let cli = locateCLI() else {
            return TailscaleStatus(installed: false)
        }
        do {
            let statusResult = try await Shell.run(cli, ["status", "--self", "--json"], timeout: 8)
            guard statusResult.status == 0,
                  let json = try? JSONValue.parse(statusResult.stdout),
                  let selfObj = json["Self"] else {
                let err = statusResult.tail(2)
                return TailscaleStatus(installed: true, online: false, error: err.isEmpty ? "Tailscale unavailable" : err)
            }
            let online = selfObj["Online"]?.bool ?? false
            let rawDNS = selfObj["DNSName"]?.string?.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            let dnsName = (rawDNS?.isEmpty == false) ? rawDNS : nil
            let hostName = selfObj["HostName"]?.string

            let serveResult = try? await Shell.run(cli, ["serve", "status"], timeout: 8)
            let serveOutput = serveResult?.output ?? ""
            let expectedURL = dnsName.map { "https://\($0):\(httpsPort)" }
            let matchesProxy = serveOutput.contains("127.0.0.1:\(localPort)")
                || serveOutput.contains("localhost:\(localPort)")
            let serveConfigured = !serveOutput.isEmpty
                && serveOutput.contains(":\(httpsPort)")
                && matchesProxy

            return TailscaleStatus(
                installed: true,
                online: online,
                dnsName: dnsName,
                hostName: hostName,
                serveConfigured: serveConfigured,
                serveURL: expectedURL,
                error: nil
            )
        } catch {
            return TailscaleStatus(installed: true, online: false, error: error.localizedDescription)
        }
    }

    public enum ServeError: LocalizedError {
        case cliMissing
        case needsTailnetEnable(url: String)
        case commandFailed(String)

        public var errorDescription: String? {
            switch self {
            case .cliMissing:
                return "Tailscale CLI was not found on this Mac."
            case .needsTailnetEnable:
                return "Enable Tailscale Serve once in your tailnet admin console, then retry."
            case .commandFailed(let detail):
                return detail.isEmpty ? "Could not configure tailscale serve." : detail
            }
        }
    }

    public static func extractSetupURL(from text: String) -> String? {
        guard let range = text.range(of: #"https://login\.tailscale\.com/\S+"#, options: .regularExpression) else {
            return nil
        }
        let cleaned = String(text[range]).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:)]}>\"'"))
        return cleaned.isEmpty ? nil : cleaned
    }

    public static func configureServe(localPort: UInt16, httpsPort: UInt16) async throws -> String {
        guard let cli = locateCLI() else { throw ServeError.cliMissing }
        let args = ["serve", "--bg", "--https=\(httpsPort)", "http://127.0.0.1:\(localPort)"]
        let result = try await Shell.run(cli, args, timeout: 15)
        let combined = result.output + "\n" + result.errorOutput
        guard result.status == 0 && !result.timedOut else {
            if let setupURL = extractSetupURL(from: combined) {
                throw ServeError.needsTailnetEnable(url: setupURL)
            }
            let detail = result.tail(3)
            throw ServeError.commandFailed(result.timedOut ? "Timed out waiting for Tailscale Serve" : detail)
        }
        let status = await detectStatus(localPort: localPort, httpsPort: httpsPort)
        return status.serveURL ?? "https://localhost:\(httpsPort)"
    }

    public static func disableServe(httpsPort: UInt16) async {
        guard let cli = locateCLI() else { return }
        _ = try? await Shell.run(cli, ["serve", "--https=\(httpsPort)", "off"], timeout: 8)
    }

    /// Returns the Mac's primary IPv4 LAN address (preferring en0), excluding loopback, link-local, and Tailscale CGNAT.
    public static func localLANAddress() -> String? {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return nil }
        defer { freeifaddrs(first) }

        var preferred: String?
        var fallback: String?

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let interface = current.pointee
            let flags = Int32(interface.ifa_flags)
            let isUp = (flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING)
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp, !isLoopback, let addr = interface.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let res = getnameinfo(addr, socklen_t(addr.pointee.sa_len),
                                      &hostname, socklen_t(hostname.count),
                                      nil, 0, NI_NUMERICHOST)
                if res == 0 {
                    let ip = String(cString: hostname)
                    let name = String(cString: interface.ifa_name)
                    if !ip.hasPrefix("169.254.") && !isTailscaleCGNAT(ip) {
                        if name == "en0" {
                            preferred = ip
                            break
                        }
                        if fallback == nil && name.hasPrefix("en") {
                            fallback = ip
                        }
                    }
                }
            }
            ptr = interface.ifa_next
        }
        return preferred ?? fallback
    }

    private static func isTailscaleCGNAT(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        return parts[0] == 100 && (64...127).contains(parts[1])
    }
}
