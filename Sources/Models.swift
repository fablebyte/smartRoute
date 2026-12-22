import Foundation
import Darwin

enum LinkKind: String, Codable { case wifi, ethernet, other, tunnel }

struct NetworkInterfaceInfo: Identifiable, Hashable {
    let name: String
    let serviceName: String?
    let hardwarePort: String?
    let address: String?
    let prefixLength: Int?
    let status: String?
    let isUp: Bool
    let kind: LinkKind
    var gateway: String? = nil
    var dns: [String] = []
    var id: String { name }
    var title: String { serviceName ?? hardwarePort ?? name }
    var subnet: Block? {
        guard let ip = address, let bits = prefixLength else { return nil }
        return Block("\(ip)/\(bits)")
    }
}

struct NetworkSnapshot {
    var interfaces: [NetworkInterfaceInfo] = []
    var defaultInterface: String?
    var defaultGateway: String?
    var tunnelNames: [String] = []
    var serviceOrder: [String] = []
    var internetInterface: String? = nil
    var vpnActive: Bool { !tunnelNames.isEmpty }
    var wifiInterfaces: [NetworkInterfaceInfo] { interfaces.filter { $0.kind == .wifi } }
    var ethernetInterfaces: [NetworkInterfaceInfo] { interfaces.filter { $0.kind == .ethernet } }
    func device(_ name: String) -> NetworkInterfaceInfo? { interfaces.first { $0.name == name } }
}

struct Problem: LocalizedError {
    let message: String
    init(_ s: String) { message = s }
    var errorDescription: String? { message }
}

struct Block: Hashable, Comparable {
    let base: UInt32
    let bits: Int
    static func ip(_ address: String) -> UInt32? {
        var a = in_addr()
        guard !address.contains("\0"), inet_pton(AF_INET, address, &a) == 1 else { return nil }
        return UInt32(bigEndian: a.s_addr)
    }
    static func string(_ value: UInt32) -> String {
        [24, 16, 8, 0].map { String((value >> $0) & 255) }.joined(separator: ".")
    }
    static func mask(_ p: Int) -> UInt32 { p == 0 ? 0 : UInt32.max << (32 - p) }
    init?(_ text: String) {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), let addr = Self.ip(String(parts[0])) else { return nil }
        var n = 32
        if parts.count == 2 {
            guard let length = Int(parts[1]), String(length) == parts[1], (0...32).contains(length) else { return nil }
            n = length
        }
        bits = n
        base = addr & Self.mask(n)
    }
    // Darwin's netstat abbreviates networks, e.g. 192.168, 8/5 and 172.22.30/28.
    init?(darwin text: String) {
        guard text != "default" else { self.init("0.0.0.0/0"); return }
        let p = text.split(separator: "/", omittingEmptySubsequences: false)
        guard (1...2).contains(p.count) else { return nil }
        let octets = p[0].split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(octets.count) else { return nil }
        let mask = p.count == 2 ? String(p[1]) : String(8 * octets.count)
        self.init(String(p[0]) + String(repeating: ".0", count: 4 - octets.count) + "/" + mask)
    }
    var network: String { Self.string(base) }
    var label: String { bits == 32 ? network : "\(network)/\(bits)" }
    var probe: String { bits < 31 ? Self.string(base + 1) : network }
    // Skip whole prefixes instead of scanning millions of addresses for /8 rules.
    // Prefer a host address ending in .1 after skipping an entire /24 or larger.
    func probe(excluding ranges: [Block]) -> String? {
        let first = UInt64(base) + (bits < 31 ? 1 : 0)
        let last = UInt64(base | ~Self.mask(bits)) - (bits < 31 ? 1 : 0)
        var candidate = first
        var fallback: String?
        func choose(through end: UInt64) -> String? {
            if candidate % 256 == 0 && bits < 31 {
                if candidate < end { return Self.string(UInt32(candidate + 1)) }
                fallback = Self.string(UInt32(candidate))
                return nil
            }
            return Self.string(UInt32(candidate))
        }
        for excluded in ranges.filter({ overlaps($0) }).sorted(by: { $0.base < $1.base }) {
            let start = UInt64(excluded.base)
            if start > candidate, let choice = choose(through: min(last, start - 1)) { return choice }
            let end = UInt64(excluded.base | ~Self.mask(excluded.bits))
            candidate = max(candidate, end + 1)
            if candidate > last { return fallback }
        }
        return choose(through: last) ?? fallback
    }
    var safe: Bool {
        bits >= 8 && !["0.0.0.0/8","127.0.0.0/8","169.254.0.0/16","224.0.0.0/4","240.0.0.0/4"]
            .contains { overlaps(Block($0)!) }
    }
    var isPrivate: Bool {
        ["192.168.0.0/16","10.0.0.0/8","172.16.0.0/12"].contains { Block($0)!.contains(self) }
    }
    func contains(_ other: Block) -> Bool { bits <= other.bits && base == (other.base & Self.mask(bits)) }
    func overlaps(_ other: Block) -> Bool { contains(other) || other.contains(self) }
    static func < (l: Self, r: Self) -> Bool { (l.bits, l.base) < (r.bits, r.base) }
}

struct RouteRule: Identifiable, Codable, Hashable {
    var id = UUID()
    var target: String
    var note = ""
    var enabled = true
    var block: Block? { Block(target) }
    var kind: String {
        guard let block else { return "域名" }
        return block.bits < 32 ? "网段" : "IP"
    }
    static func normalized(_ input: String) throws -> String {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let b = Block(s) {
            guard b.safe else { throw Problem("仅支持 /8 到 /32 的单播地址，不能接管默认路由或系统保留地址。") }
            guard s.split(separator: "/").first.map(String.init) == b.network else {
                throw Problem("请使用网段起始地址 \(b.label)，或删除斜杠及掩码来指定单个 IP。")
            }
            return b.label
        }
        if s.last == "." { s.removeLast() }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count > 1, s.utf8.count <= 253,
              parts.last?.contains(where: \.isLetter) == true,
              parts.allSatisfy({ part in
                (1...63).contains(part.count) && part.first != "-" && part.last != "-" &&
                part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
              }) else { throw Problem("请输入 IPv4、CIDR 网段或完整域名。请去掉协议、端口、路径和通配符。") }
        return s
    }
}

struct Profile: Codable, Equatable {
    var wifi = ""
    var lan = ""
    var rules: [RouteRule] = []
    var proxyExceptions = false
    var enabled: [RouteRule] { rules.filter(\.enabled) }
}
struct RouteSpec: Codable, Hashable {
    let target: String
    let gateway: String
    let device: String
    var isValid: Bool {
        guard let b = Block(target), b.safe, b.label == target, let g = Block(gateway),
              g.bits == 32, g.safe, g.network == gateway, device.range(of: #"^en[0-9]+$"#, options: .regularExpression) != nil else { return false }
        return true
    }
}
struct Change: Codable, Equatable {
    var before: [String]
    var after: [String]
}
struct Session: Codable, Equatable {
    var profile: Profile
    var owned: [RouteSpec] = []
    var order: Change?
    var proxy: Change?
    var proxyService = ""
    var resolved = [String:[String]]()
    var wiredAddress = ""
    var gateway = ""
    var pending = false
    var samples: [String:String] = [:]
    var wirelessAddress = ""
}
extension Session {
    // Sessions saved before per-rule samples were introduced must remain restorable.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(profile: try c.decode(Profile.self, forKey: .profile))
        owned = try c.decode([RouteSpec].self, forKey: .owned)
        order = try c.decodeIfPresent(Change.self, forKey: .order)
        proxy = try c.decodeIfPresent(Change.self, forKey: .proxy)
        proxyService = try c.decode(String.self, forKey: .proxyService)
        resolved = try c.decode([String:[String]].self, forKey: .resolved)
        wiredAddress = try c.decode(String.self, forKey: .wiredAddress)
        gateway = try c.decode(String.self, forKey: .gateway)
        pending = try c.decode(Bool.self, forKey: .pending)
        samples = try c.decodeIfPresent([String:String].self, forKey: .samples) ?? [:]
        wirelessAddress = try c.decodeIfPresent(String.self, forKey: .wirelessAddress) ?? ""
    }
}
struct Settings: Codable {
    var draft = Profile()
    var session: Session?
}

enum Resolver {
    static func addresses(_ domain: String) throws -> [String] {
        guard try RouteRule.normalized(domain) == domain, Block(domain) == nil else { throw Problem("域名格式无效。") }
        let output = ProcessRunner.output("/usr/bin/dscacheutil", ["-q", "host", "-a", "name", domain]) ?? ""
        let result = output.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let p = line.split(whereSeparator: \.isWhitespace)
            guard p.count == 2, p[0] == "ip_address:", Block.ip(String(p[1])) != nil else { return nil }
            return String(p[1])
        }
        guard !result.isEmpty else { throw Problem("系统 DNS 未返回 \(domain) 的 IPv4 地址。请确认 VPN 和公司 DNS，或直接使用 IP。") }
        return Set(result).sorted()
    }
}

struct TableRow {
    let block: Block
    let device: String
    let gateway: String
    let flags: String
    var scoped: Bool { flags.contains("I") }
    func matches(_ s: RouteSpec) -> Bool {
        !scoped && block.label == s.target && gateway == s.gateway && device == s.device &&
        flags.contains("2") && flags.contains("S") && flags.contains("G")
    }
    static func parse(_ raw: String) -> [Self] {
        raw.split(whereSeparator: \.isNewline).compactMap {
            let p = $0.split(whereSeparator: \.isWhitespace)
            guard p.count >= 4, let b = Block(darwin: String(p[0])), p[2].contains("U") else { return nil }
            return Self(block: b, device: String(p[3]), gateway: String(p[1]), flags: String(p[2]))
        }
    }
    static func read() throws -> [Self] {
        guard let s = ProcessRunner.output("/usr/sbin/netstat", ["-rn","-f","inet"]) else { throw Problem("无法读取 IPv4 路由表。") }
        let rows = parse(s)
        guard !rows.isEmpty else { throw Problem("路由表为空，已暂停操作。") }
        return rows
    }
}
