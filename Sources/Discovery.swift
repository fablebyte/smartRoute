import Darwin
import Foundation
import SystemConfiguration

enum ProcessRunner {
    // Only short-lived, read-only utilities use this runner. Privilege prompts
    // deliberately use a separate path without this timeout.
    static func output(_ executable: String, _ arguments: [String]) -> String? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        process.environment = ["LC_ALL": "C", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        do { try process.run() } catch { return nil }
        let timeout = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 6, execute: timeout)
        defer { timeout.cancel() }
        let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum NetworkDiscovery {
    private struct Service {
        var name: String
        var device: String?
        var port: String?
        var kind: LinkKind = .other
        var enabled = true
        var gateway: String?
        var dns: [String] = []
    }

    private struct Link {
        var up = false
        var address: String?
        var prefix: Int?
    }

    static func snapshot() -> NetworkSnapshot {
        let services = currentServices()
        let links = activeLinks()
        let table = ProcessRunner.output("/usr/sbin/netstat", ["-rn", "-f", "inet"]) ?? ""
        var gateways: [String: String] = [:]
        var defaultDevice: String?
        var tunnels = Set(links.compactMap { name, link in
            name.hasPrefix("utun") && link.up && link.address != nil ? name : nil
        })
        for line in table.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 4, fields[2].contains("U") else { continue }
            let name = String(fields[3])
            if fields[0] == "default", isIPv4(String(fields[1])) {
                gateways[name] = String(fields[1])
                if !fields[2].contains("I") { defaultDevice = name }
            }
            if name.hasPrefix("utun") { tunnels.insert(name) }
        }
        var result = NetworkSnapshot()
        result.serviceOrder = services.map(\.name)
        for service in services where service.enabled {
            guard let device = service.device, device.hasPrefix("en"),
                  !result.interfaces.contains(where: { $0.name == device }) else { continue }
            let link = links[device] ?? Link()
            var info = NetworkInterfaceInfo(name: device, serviceName: service.name,
                hardwarePort: service.port, address: link.address, prefixLength: link.prefix,
                status: link.up ? "active" : "inactive", isUp: link.up && link.address != nil,
                kind: service.kind)
            if info.isUp {
                info.gateway = gateways[device] ?? service.gateway
                info.dns = service.dns
            }
            result.interfaces.append(info)
        }
        // Even if the preferences service is temporarily unavailable, the
        // connected hardware can be displayed. Never invent a service order.
        if services.isEmpty, let hardware = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] {
            for port in hardware {
                guard let name = SCNetworkInterfaceGetBSDName(port) as String?,
                      let link = links[name], link.up, link.address != nil else { continue }
                let type = linkKind(of: port)
                guard type == .wifi || type == .ethernet else { continue }
                var info = NetworkInterfaceInfo(name: name, serviceName: nil,
                    hardwarePort: SCNetworkInterfaceGetLocalizedDisplayName(port) as String?,
                    address: link.address, prefixLength: link.prefix, status: "active",
                    isUp: true, kind: type)
                info.gateway = gateways[name]
                result.interfaces.append(info)
            }
        }
        let primary = route("default")
        result.defaultInterface = primary?.interface ?? defaultDevice
        result.defaultGateway = primary?.gateway ?? result.defaultInterface.flatMap { gateways[$0] }
        // route get consults the kernel only. No probe or DNS request leaves the machine.
        result.internetInterface = route("1.1.1.1")?.interface
        if let name = result.internetInterface, name.hasPrefix("utun") { tunnels.insert(name) }
        result.tunnelNames = tunnels.sorted()
        return result
    }

    static func route(_ ip: String) -> (interface: String, gateway: String?)? {
        guard ip == "default" || isIPv4(ip),
              let text = ProcessRunner.output("/sbin/route", ["-n", "get", ip]) else { return nil }
        var device: String?
        var gateway: String?
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            switch parts[0].trimmingCharacters(in: .whitespaces) {
            case "interface": device = value
            case "gateway": gateway = isIPv4(value) ? value : nil
            default: break
            }
        }
        guard let device, !device.isEmpty else { return nil }
        return (device, gateway)
    }

    static func serviceOrder() -> [String] {
        currentServices().map(\.name)
    }

    private static func isIPv4(_ value: String) -> Bool {
        var address = in_addr()
        return !value.utf8.contains(0) && inet_pton(AF_INET, value, &address) == 1
    }

    private static func linkKind(of port: SCNetworkInterface) -> LinkKind {
        let type = SCNetworkInterfaceGetInterfaceType(port) as String?
        if type == kSCNetworkInterfaceTypeIEEE80211 as String { return .wifi }
        if type == kSCNetworkInterfaceTypeEthernet as String { return .ethernet }
        return .other
    }

    private static func activeLinks() -> [String: Link] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return [:] }
        defer { freeifaddrs(first) }
        var links: [String: Link] = [:]
        for item in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = item.pointee
            let name = String(cString: entry.ifa_name)
            var link = links[name] ?? Link()
            let flags = Int32(entry.ifa_flags)
            link.up = flags & IFF_UP != 0 && flags & IFF_RUNNING != 0
            if let addr = entry.ifa_addr, addr.pointee.sa_family == AF_INET,
               let mask = entry.ifa_netmask, link.address == nil {
                var address = UnsafeRawPointer(addr).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr
                let bits = UnsafeRawPointer(mask).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr.s_addr
                var output = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                if inet_ntop(AF_INET, &address, &output, socklen_t(output.count)) != nil {
                    let ip = String(cString: output)
                    if ip != "0.0.0.0", !ip.hasPrefix("169.254.") {
                        link.address = ip
                        link.prefix = bits.nonzeroBitCount
                    }
                }
            }
            links[name] = link
        }
        return links
    }

    // Preserve every entry for -ordernetworkservices, including disabled
    // services and VPN rows with an empty Device field.
    private static func listedServices() -> [Service] {
        guard let text = ProcessRunner.output("/usr/sbin/networksetup", ["-listnetworkserviceorder"]) else { return [] }
        return parseServiceOrder(text)
    }

    private static func parseServiceOrder(_ text: String) -> [Service] {
        var rows: [Service] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("(Hardware Port: "), let split = line.range(of: ", Device: ", options: .backwards),
               !rows.isEmpty, line.last == ")" {
                let port = String(line[..<split.lowerBound].dropFirst("(Hardware Port: ".count))
                let device = String(line[split.upperBound...].dropLast())
                rows[rows.count - 1].device = device.isEmpty ? nil : device
                rows[rows.count - 1].port = port
                if port == "Wi-Fi" || port == "AirPort" {
                    rows[rows.count - 1].kind = .wifi
                } else if port.contains("Ethernet") || port.contains("LAN") {
                    rows[rows.count - 1].kind = .ethernet
                }
            } else if line.first == "(", let close = line.firstIndex(of: ")") {
                let index = line[..<close].dropFirst()
                guard !index.isEmpty, index.allSatisfy({ $0.isNumber || $0 == "*" }) else { continue }
                var name = line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
                let disabled = index.contains("*") || name.first == "*"
                if name.first == "*" { name = name.dropFirst().trimmingCharacters(in: .whitespaces) }
                if !name.isEmpty { rows.append(Service(name: name, enabled: !disabled)) }
            }
        }
        return rows
    }

    private static func currentServices() -> [Service] {
        let listed = listedServices()
        guard let prefs = SCPreferencesCreate(nil, "DualLink" as CFString, nil),
              let set = SCNetworkSetCopyCurrent(prefs),
              let services = SCNetworkSetCopyServices(set) as? [SCNetworkService] else { return listed }
        let store = SCDynamicStoreCreate(nil, "DualLink" as CFString, nil, nil)
        var byID: [String: Service] = [:]
        for service in services {
            guard let id = SCNetworkServiceGetServiceID(service) as String?,
                  let name = SCNetworkServiceGetName(service) as String? else { continue }
            var row = Service(name: name, enabled: SCNetworkServiceGetEnabled(service))
            if let interface = SCNetworkServiceGetInterface(service) {
                row.device = SCNetworkInterfaceGetBSDName(interface) as String?
                row.port = SCNetworkInterfaceGetLocalizedDisplayName(interface) as String?
                row.kind = linkKind(of: interface)
            }
            func details(_ component: String, _ domain: String = "State") -> [String: Any] {
                guard let store else { return [:] }
                let key = "\(domain):/Network/Service/\(id)/\(component)" as CFString
                return SCDynamicStoreCopyValue(store, key) as? [String: Any] ?? [:]
            }
            if let gateway = (details("IPv4")["Router"] ?? details("IPv4", "Setup")["Router"]) as? String,
               isIPv4(gateway) { row.gateway = gateway }
            let servers = details("DNS", "Setup")["ServerAddresses"] as? [String] ?? []
            let active = details("DNS")["ServerAddresses"] as? [String] ?? []
            row.dns = (servers.isEmpty ? active : servers).filter(isIPv4)
            byID[id] = row
        }
        if !listed.isEmpty {
            return listed.map { row in
                guard var configured = byID.values.first(where: { $0.name == row.name }) else { return row }
                configured.device = configured.device ?? row.device
                configured.port = row.port ?? configured.port
                if configured.kind == .other { configured.kind = row.kind }
                return configured
            }
        }
        guard let order = SCNetworkSetGetServiceOrder(set) as? [String], Set(order) == Set(byID.keys) else { return [] }
        return order.compactMap { byID[$0] }
    }
}
