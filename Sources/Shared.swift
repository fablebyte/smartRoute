// ============================================================================
// Shared.swift —— SmartRoute Lite 应用与守护进程共用代码
//
// 分流机制（不修改系统路由表）：
//   · 内网规则命中 → 内建本地代理 127.0.0.1:51902（出站 socket 绑定网线网卡）
//   · 未命中     → DIRECT（走默认路由 = Wi-Fi）
//   · PAC 应用为系统代理，浏览器等自动生效
// ============================================================================

import Foundation

// MARK: - 常量端口（全部 50000 开头）

let kApiPortDefault = 51901        // 守护进程 PAC/API 端口
let kSplitProxyPort = 51902        // 内建分流代理（绑定网线网卡）端口

// MARK: - 数据模型

struct CidrRule: Codable, Equatable {
    var cidr: String
    var note: String
    var isEnabled: Bool

    init(cidr: String, note: String = "", isEnabled: Bool = true) {
        self.cidr = cidr
        self.note = note
        self.isEnabled = isEnabled
    }

    enum CodingKeys: String, CodingKey { case cidr, note, isEnabled }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cidr = try c.decodeIfPresent(String.self, forKey: .cidr) ?? ""
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
    }
}

struct DomainRule: Codable, Equatable {
    var domain: String
    var note: String
    var isEnabled: Bool

    init(domain: String, note: String = "", isEnabled: Bool = true) {
        self.domain = domain
        self.note = note
        self.isEnabled = isEnabled
    }

    enum CodingKeys: String, CodingKey { case domain, note, isEnabled }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        domain = try c.decodeIfPresent(String.self, forKey: .domain) ?? ""
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
    }
}

/// 分流出口：
///   nic    —— 内建本地代理（出站绑定指定网卡，内网走网线）
///   socks5 —— 外部 SOCKS5 代理（如 EasyConnect 容器 61002）
///   http   —— 外部 HTTP 代理
struct ProxyTarget: Codable, Equatable {
    var type: String       // "nic" | "socks5" | "http"
    var host: String       // 外部代理主机（nic 模式不使用）
    var port: Int          // 外部代理端口（nic 模式不使用）
    var nicName: String    // "auto"（任一有线网卡）或具体接口名如 "en5"

    init(type: String = "nic", host: String = "127.0.0.1", port: Int = 61002, nicName: String = "auto") {
        self.type = type
        self.host = host
        self.port = port
        self.nicName = nicName
    }

    enum CodingKeys: String, CodingKey { case type, host, port, nicName }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? "nic"
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? "127.0.0.1"
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? 61002
        nicName = try c.decodeIfPresent(String.self, forKey: .nicName) ?? "auto"
    }
}

struct SRLConfig: Codable {
    var version: Int
    var isEnabled: Bool
    var listenPort: Int            // PAC/API 端口（固定 51901）
    var splitProxyPort: Int        // 内建分流代理端口（固定 51902）
    var proxy: ProxyTarget
    var cidrRules: [CidrRule]
    var domainRules: [DomainRule]
    var autoSyncOnNetworkChange: Bool
    var wifiFirst: Bool            // 开启分流时把 Wi-Fi 服务排到首位（服务顺序，非路由表）
    var watchdog: Bool             // 看门狗：系统代理被外部修改时自动恢复（无感知保障）
    var internetProxy: String      // 外网兜底代理 "host:port"（如 Clash 127.0.0.1:7897），空 = 直连
    var bypassDomains: [String]

    init(isEnabled: Bool = true,
         listenPort: Int = kApiPortDefault,
         splitProxyPort: Int = kSplitProxyPort,
         proxy: ProxyTarget = ProxyTarget(),
         cidrRules: [CidrRule] = [],
         domainRules: [DomainRule] = [],
         autoSyncOnNetworkChange: Bool = true,
         wifiFirst: Bool = true,
         watchdog: Bool = true,
         internetProxy: String = "127.0.0.1:7897",
         bypassDomains: [String] = ["127.0.0.1", "localhost", "*.local", "169.254/*"]) {
        self.version = 1
        self.isEnabled = isEnabled
        self.listenPort = listenPort
        self.splitProxyPort = splitProxyPort
        self.proxy = proxy
        self.cidrRules = cidrRules
        self.domainRules = domainRules
        self.autoSyncOnNetworkChange = autoSyncOnNetworkChange
        self.wifiFirst = wifiFirst
        self.watchdog = watchdog
        self.internetProxy = internetProxy
        self.bypassDomains = bypassDomains
    }

    enum CodingKeys: String, CodingKey {
        case version, isEnabled, listenPort, splitProxyPort, proxy
        case cidrRules, domainRules
        case autoSyncOnNetworkChange, wifiFirst, watchdog, internetProxy, bypassDomains
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        listenPort = try c.decodeIfPresent(Int.self, forKey: .listenPort) ?? kApiPortDefault
        splitProxyPort = try c.decodeIfPresent(Int.self, forKey: .splitProxyPort) ?? kSplitProxyPort
        proxy = try c.decodeIfPresent(ProxyTarget.self, forKey: .proxy) ?? ProxyTarget()
        cidrRules = try c.decodeIfPresent([CidrRule].self, forKey: .cidrRules) ?? []
        domainRules = try c.decodeIfPresent([DomainRule].self, forKey: .domainRules) ?? []
        autoSyncOnNetworkChange = try c.decodeIfPresent(Bool.self, forKey: .autoSyncOnNetworkChange) ?? true
        wifiFirst = try c.decodeIfPresent(Bool.self, forKey: .wifiFirst) ?? true
        watchdog = try c.decodeIfPresent(Bool.self, forKey: .watchdog) ?? true
        internetProxy = try c.decodeIfPresent(String.self, forKey: .internetProxy) ?? "127.0.0.1:7897"
        bypassDomains = try c.decodeIfPresent([String].self, forKey: .bypassDomains)
            ?? ["127.0.0.1", "localhost", "*.local", "169.254/*"]
    }

    /// 默认规则：常用内网大段默认启用（192.168/16 与家庭 Wi-Fi 常见同段，默认停用）
    static func `default`() -> SRLConfig {
        return SRLConfig(
            isEnabled: true,
            cidrRules: [
                CidrRule(cidr: "10.0.0.0/8", note: "A类内网（公司内网常见）", isEnabled: true),
                CidrRule(cidr: "172.16.0.0/12", note: "B类内网", isEnabled: true),
                CidrRule(cidr: "192.168.0.0/16", note: "C类内网（可能与Wi-Fi同段，按需启用）", isEnabled: false)
            ],
            domainRules: []
        )
    }
}

// MARK: - 校验

func isValidIPv4(_ s: String) -> Bool {
    let parts = s.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 4 else { return false }
    for p in parts {
        guard let v = Int(p), p.allSatisfy({ $0.isNumber }), v >= 0, v <= 255 else { return false }
        if p.count > 1 && p.hasPrefix("0") { return false }
    }
    return true
}

/// 解析 CIDR。纯 IP 视为 /32。非法返回 nil。
func parseCidr(_ s: String) -> (ip: String, prefix: Int)? {
    let trimmed = s.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty else { return nil }
    if trimmed.contains("/") {
        let seg = trimmed.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard seg.count == 2 else { return nil }
        let ip = String(seg[0])
        guard isValidIPv4(ip), let p = Int(seg[1]), p >= 1, p <= 32 else { return nil }
        return (ip, p)
    }
    guard isValidIPv4(trimmed) else { return nil }
    return (trimmed, 32)
}

func isValidCidrRule(_ s: String) -> Bool {
    guard let parsed = parseCidr(s) else { return false }
    if parsed.ip == "0.0.0.0" && parsed.prefix == 0 { return false }
    return true
}

func isValidDomainRule(_ s: String) -> Bool {
    let d = s.trimmingCharacters(in: .whitespaces).lowercased()
    guard !d.isEmpty, d.count <= 253 else { return false }
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-*_")
    guard d.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return false }
    guard d.contains(".") else { return false }
    return true
}

/// 网卡名："auto" 或 en5 / en0 等接口名
func isValidNicName(_ s: String) -> Bool {
    let n = s.trimmingCharacters(in: .whitespaces).lowercased()
    if n == "auto" { return true }
    guard !n.isEmpty, n.count <= 20 else { return false }
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789")
    return n.unicodeScalars.allSatisfy({ allowed.contains($0) })
}

/// 外网兜底代理 "host:port"（host 允许域名/IP）
func isValidInternetProxy(_ s: String) -> Bool {
    let t = s.trimmingCharacters(in: .whitespaces)
    if t.isEmpty { return true }  // 空 = 直连
    let seg = t.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
    guard seg.count == 2, !seg[0].isEmpty, seg[0].count <= 253 else { return false }
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_")
    guard seg[0].unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return false }
    guard let p = Int(seg[1]), p >= 1, p <= 65535 else { return false }
    return true
}

func prefixToDottedMask(_ prefix: Int) -> String {
    let p = max(0, min(32, prefix))
    var mask: UInt32 = 0
    if p > 0 {
        mask = ~UInt32(0) << (32 - UInt32(p))
    }
    let bytes = [(mask >> 24) & 0xFF, (mask >> 16) & 0xFF, (mask >> 8) & 0xFF, mask & 0xFF]
    return bytes.map { String($0) }.joined(separator: ".")
}

// MARK: - PAC 生成

func proxyDirective(_ cfg: SRLConfig) -> String {
    switch cfg.proxy.type.lowercased() {
    case "http":
        let h = cfg.proxy.host.trimmingCharacters(in: .whitespaces)
        return "PROXY \(h):\(max(1, min(65535, cfg.proxy.port)))"
    case "socks5":
        let h = cfg.proxy.host.trimmingCharacters(in: .whitespaces)
        let port = max(1, min(65535, cfg.proxy.port))
        return "SOCKS5 \(h):\(port); SOCKS \(h):\(port)"
    default:  // nic —— 内建分流代理（出站绑定网线网卡）
        let port = max(1, min(65535, cfg.splitProxyPort))
        return "SOCKS5 127.0.0.1:\(port); SOCKS 127.0.0.1:\(port)"
    }
}

func pacEscape(_ s: String) -> String {
    return s
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
}

/// 由配置生成 PAC：命中规则 → 分流出口；其余 → DIRECT（外网走默认路由/Wi-Fi）
func buildPAC(_ cfg: SRLConfig) -> String {
    let proxyStr = pacEscape(proxyDirective(cfg))
    var lines: [String] = []
    lines.append("// SmartRoute Lite 自动生成的 PAC —— 由守护进程根据规则动态生成")
    lines.append("// 内网规则命中 → 本地分流代理（绑定网线网卡）；其余 DIRECT（走 Wi-Fi）。不修改系统路由表。")
    lines.append("")
    lines.append("function FindProxyForURL(url, host) {")
    lines.append("    host = String(host).toLowerCase();")
    lines.append("    var PROXY = \"\(proxyStr)\";")
    lines.append("")

    let enabledDomains = cfg.domainRules.filter { $0.isEnabled }
    lines.append("    // ===== 域名规则（\(enabledDomains.count) 条） =====")
    if enabledDomains.isEmpty {
        lines.append("    // （无启用中的域名规则）")
    } else {
        var conds: [String] = []
        for r in enabledDomains {
            let d = r.domain.lowercased()
            conds.append("shExpMatch(host, \"\(pacEscape(d))\")")
            if !d.contains("*") {
                conds.append("shExpMatch(host, \"*.\(pacEscape(d))\")")
            }
        }
        lines.append("    if (\(conds.joined(separator: " || "))) return PROXY;")
    }
    lines.append("")

    let enabledCidrs = cfg.cidrRules.filter { $0.isEnabled }
    lines.append("    // ===== 网段规则（\(enabledCidrs.count) 条） =====")
    lines.append("    var ip = dnsResolve(host);")
    lines.append("    if (ip) {")
    for r in enabledCidrs {
        guard let parsed = parseCidr(r.cidr) else { continue }
        if parsed.prefix == 32 {
            lines.append("        if (ip === \"\(parsed.ip)\") return PROXY;")
        } else {
            lines.append("        if (isInNet(ip, \"\(parsed.ip)\", \"\(prefixToDottedMask(parsed.prefix))\")) return PROXY;")
        }
    }
    lines.append("    }")
    lines.append("")
    let fallback = cfg.internetProxy.trimmingCharacters(in: .whitespaces)
    if fallback.isEmpty {
        lines.append("    // 外网兜底：直连（走 Wi-Fi 默认路由）")
        lines.append("    return \"DIRECT\";")
    } else {
        lines.append("    // 外网兜底：走本地代理（如 Clash，关闭时自动回退直连）")
        lines.append("    return \"PROXY \(pacEscape(fallback)); DIRECT\";")
    }
    lines.append("}")
    return lines.joined(separator: "\n") + "\n"
}
