import Foundation

// Run with ./test.command from the repository root.
// No code for applying settings or running privileged commands is linked.
@main
struct Checks {
    private static var count = 0

    static func main() {
        do {
            if CommandLine.arguments.dropFirst().elementsEqual(["--inspect"]) {
                try inspect()
                return
            }
            guard CommandLine.arguments.count == 1 else { throw Problem("用法：Checks [--inspect]") }
            try validation()
            try routes()
            try planning()
            print("通过 \(count) 项离线检查。")
        } catch {
            FileHandle.standardError.write(Data("检查失败：\(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    static func check(_ value: Bool, _ name: String, line: UInt = #line) throws {
        guard value else { throw Problem("Checks.swift 第 \(line) 行，\(name)") }
        count += 1
    }

    static func rejects<T>(_ name: String, line: UInt = #line, _ test: () throws -> T) throws {
        do { _ = try test() }
        catch let issue as Problem {
            try check(!issue.message.isEmpty, name, line: line)
            return
        }
        throw Problem("Checks.swift 第 \(line) 行，应拒绝 \(name)")
    }

    static func validation() throws {
        for (raw, expected) in [
            ("  Portal.Example.COM.\n", "portal.example.com"),
            ("10.1.2.3/32", "10.1.2.3"),
            ("10.1.0.0/16", "10.1.0.0/16"),
            ("192.168.0.0/16", "192.168.0.0/16")
        ] {
            try check(try RouteRule.normalized(raw) == expected, raw)
        }
        for raw in [
            "", "0.0.0.0/0", "128.0.0.0/1", "127.0.0.1", "169.254.1.5", "224.1.2.3",
            "255.255.255.255", "10.0.0.1/24", "10.0.0.0/33", "10.0.0.0/-1",
            "10.0.0.0/08", "10.00.0.1", "10.1.1", "10.0.0.1\0", "10.0.0.999",
            "host", "a..example", "a-.example", "*.example.com", "portal.example.com:8080",
            "https://portal.example.com", "2001:db8::1", String(repeating: "a", count: 64) + ".com"
        ] { try rejects(raw) { try RouteRule.normalized(raw) } }

        try check(Block("192.168.50.11/24")?.label == "192.168.50.0/24", "网段起始值")
        try check(Block("172.22.30.0/28")?.probe == "172.22.30.1", "网段检查样本")
        try check(Block("172.31.255.255")?.isPrivate == true, "私网边界")
        try check(Block("172.32.0.0")?.isPrivate == false, "私网之外")
        try check(Block("192.168.0.0/16")!.contains(Block("192.168.50.11")!), "父网段")
        let valid = RouteSpec(target: "10.8.0.0/16", gateway: "192.168.50.254", device: "en0")
        try check(valid.isValid, "有线路由")
        for spec in [
            RouteSpec(target: "0.0.0.0/0", gateway: valid.gateway, device: "en0"),
            RouteSpec(target: valid.target, gateway: "127.0.0.1", device: "en0"),
            RouteSpec(target: valid.target, gateway: valid.gateway, device: "utun90"),
            RouteSpec(target: "10.8.0.1/16", gateway: valid.gateway, device: "en0")
        ] { try check(!spec.isValid, "拒绝非法路由 \(spec)") }
    }

    static let table = """
    Routing tables
    Internet:
    Destination        Gateway            Flags               Netif Expire
    default            172.22.30.1        UGScg                 en1
    default            192.168.50.254    UGScIg                en0
    1                  203.0.113.1       UGSc               utun90
    8/5                203.0.113.1       UGSc               utun90
    128.0/1            203.0.113.1       UGSc               utun90
    172.22.30/28       link#15            UCS                   en1      !
    192.168.50        link#7             UCS                   en0      !
    192.168.50.254    aa:bb:cc:dd:ee:ff  UHLWIir               en0   1162
    10.9               192.168.50.254    GSc                   en0
    bad route
    """

    static func routes() throws {
        let rows = TableRow.parse(table)
        try check(rows.map(\.block.label) == [
            "0.0.0.0/0","0.0.0.0/0","1.0.0.0/8","8.0.0.0/5","128.0.0.0/1",
            "172.22.30.0/28","192.168.50.0/24","192.168.50.254"
        ], "Darwin 路由表缩写和无效行")
        try check(rows.filter(\.scoped).count == 2, "接口作用域")
        let owned = RouteSpec(target: "10.8.0.0/16", gateway: "192.168.50.254", device: "en0")
        for (entry, ours) in [
            ("10.8 192.168.50.254 UGS2c en0", true),
            ("10.8 192.168.50.254 UGSc en0", false),
            ("10.8 192.168.50.254 UGS2Ic en0", false),
            ("10.8 192.168.50.1 UGS2c en0", false),
            ("10.8 192.168.50.254 UGS2c utun90", false),
            ("10.9 192.168.50.254 UGS2c en0", false)
        ] { try check(TableRow.parse(entry).first?.matches(owned) == ours, "路由归属 \(entry)") }
    }

    static func planning() throws {
        let wifi = NetworkInterfaceInfo(name: "en1", serviceName: "Wi-Fi", hardwarePort: "Wi-Fi",
            address: "172.22.30.10", prefixLength: 28, status: "active", isUp: true,
            kind: .wifi, gateway: "172.22.30.1")
        let wired = NetworkInterfaceInfo(name: "en0", serviceName: "Ethernet", hardwarePort: "Ethernet",
            address: "192.168.50.11", prefixLength: 24, status: "active", isUp: true,
            kind: .ethernet, gateway: "192.168.50.254")
        var network = NetworkSnapshot(interfaces: [wifi, wired], defaultInterface: "en1",
            defaultGateway: wifi.gateway, tunnelNames: ["utun90"],
            serviceOrder: ["Wi-Fi", "Ethernet", "SSL VPN"], internetInterface: "utun90")
        try check(Profile().rules.isEmpty, "首次安装不预置本地规则")
        var profile = Profile(wifi: "en1", lan: "en0", rules: ["10.20.0.0/16", "10.30.0.0/16", "192.168.0.0/16", "10.41.1.2"].map { RouteRule(target: $0) })
        let fixed = TableRow.parse(table)
        func make(_ targets: [String], extra: String = "", dns: [String] = []) throws -> Preview {
            var copy = profile
            copy.rules = targets.map { RouteRule(target: $0) }
            return try Planner.build(copy, network, fixed + TableRow.parse(extra), ["*.local"]) { _ in dns }
        }
        let starter = try Planner.build(profile, network, fixed, []) { _ in throw Problem("初始规则无需 DNS") }
        try check(Set(starter.session.owned.map(\.target)) == Set(profile.enabled.map(\.target)), "初始规则完整")
        try check(starter.session.owned.allSatisfy { $0.device == "en0" && $0.gateway == wired.gateway && $0.isValid }, "有线网关")
        try check(starter.session.order == nil, "Wi-Fi 已优先")
        try check(starter.warnings.contains { $0.contains("VPN") }, "隧道提示")
        try check(starter.session.wirelessAddress == wifi.address, "记录热点地址")
        network.interfaces[0] = NetworkInterfaceInfo(name: "en1", serviceName: "Wi-Fi", hardwarePort: "Wi-Fi",
            address: "192.168.0.12", prefixLength: 24, status: "active", isUp: true,
            kind: .wifi, gateway: "192.168.0.1")
        let broad = "192.168.0.0/16"
        let hotspot = try make([broad])
        try check(hotspot.session.samples[broad] == "192.168.1.1", "样本避开热点直连网段")
        let nested = try make([broad], extra: """
        192.168.2.1 203.0.113.1 UGHS utun90
        192.168.1 203.0.113.1 UGSc utun90
        192.168.2.2 203.0.113.1 UGHSI utun90
        """)
        try check(nested.session.samples[broad] == "192.168.2.2", "样本避开热点和多条优先 VPN 路由，忽略接口作用域")
        try check(nested.session.owned.map(\.target) == [broad], "样本调整不改写目标网段")
        try rejects("VPN 已覆盖整个网段") {
            try make([broad], extra: "192.168.0/17 203.0.113.1 UGSc utun90\n192.168.128/17 203.0.113.1 UGSc utun90")
        }
        network.interfaces[0] = wifi
        let two = try make(["10.4.0.0/31"], extra: "10.4.0.0 203.0.113.1 UGHS utun90")
        try check(two.session.samples["10.4.0.0/31"] == "10.4.0.1", "/31 的第二个地址可作样本")
        let host = try make(["10.2.3.4"])
        try check(host.session.samples["10.2.3.4"] == "10.2.3.4", "单 IP 查询原地址")
        let local = try make(["192.168.50.0/24", "192.168.50.21"])
        try check(local.session.owned.isEmpty && local.details.count == 2, "直连网段无需新增路由")
        try rejects("直连网段内已有的 VPN 主机路由") { try make(["192.168.50.21"], extra:"192.168.50.21 203.0.113.1 UGHS utun90") }
        let multiple = try make(["10.3.0.0/16", "10.3.1.9", "app.example.com"], dns: ["10.3.1.9","10.3.1.10"])
        try check(multiple.session.owned.map(\.target) == ["10.3.0.0/16","10.3.1.9","10.3.1.10"], "域名多地址去重，保留明确指定的更长前缀")
        try check(multiple.session.resolved["app.example.com"]?.count == 2, "保留解析结果")
        try check(multiple.session.proxy == nil, "默认不修改代理")
        let existing = try make(["10.3.0.0/16"], extra: "10.3 192.168.50.254 UGSc en0")
        try check(existing.session.owned.isEmpty, "保留现有有线路由")
        let vpn = try make(["10.0.0.0/8"], extra: "10.6 203.0.113.1 UGSc utun90")
        try check(vpn.warnings.contains { $0.contains("10.6.0.0/16") && $0.contains("utun90") }, "更具体的隧道路由告警")
        try rejects("同范围 VPN 路由") { try make(["10.6.0.0/16"], extra: "10.6 203.0.113.1 UGSc utun90") }
        try rejects("黑洞路由") { try make(["10.6.0.0/16"], extra: "10.6 192.168.50.254 UGSB en0") }
        try rejects("Wi-Fi 网段冲突") { try make(["172.22.30.1"]) }
        try rejects("空规则集") { try make([]) }
        try rejects("空解析结果") { try make(["app.example.com"]) }
        for ip in ["127.0.0.1", "198.18.1.1", "198.19.99.1", "::1", "172.22.30.2"] {
            try rejects("非法或冲突的域名结果 \(ip)") { try make(["app.example.com"], dns: [ip]) }
        }
        profile.rules = [RouteRule(target: "app.example.com", enabled: false), RouteRule(target: "10.0.0.1")]
        let enabledOnly = try Planner.build(profile, network, fixed, []) { _ in throw Problem("禁用的域名不得解析") }
        try check(enabledOnly.session.owned.map(\.target) == ["10.0.0.1"], "禁用的规则不生效")
        network.serviceOrder = ["SSL VPN","Ethernet","Bridge","Wi-Fi"]
        profile.proxyExceptions = true
        let reordered = try make(["10.0.0.1"])
        try check(reordered.session.order?.before == network.serviceOrder, "记录原顺序")
        try check(reordered.session.order?.after == ["SSL VPN","Wi-Fi","Bridge","Ethernet"], "只调整物理网卡位置")
        try check(reordered.session.proxy == Change(before: ["*.local"], after: ["*.local","10.0.0.1"]), "代理原例外保留")
        let data = try JSONEncoder().encode(reordered.session)
        try check(try JSONDecoder().decode(Session.self, from: data) == reordered.session, "恢复记录序列化")
        var old = try JSONSerialization.jsonObject(with: data) as! [String:Any]
        old.removeValue(forKey: "wirelessAddress")
        old.removeValue(forKey: "samples")
        let legacy = try JSONDecoder().decode(Session.self, from: JSONSerialization.data(withJSONObject: old))
        try check(legacy.samples.isEmpty && legacy.wirelessAddress.isEmpty && legacy.owned == reordered.session.owned, "旧版恢复记录可读取")
        network.interfaces[1].gateway = nil
        try rejects("有线网关缺失") { try make(["10.0.0.1"]) }
        network.interfaces[1].gateway = "192.168.51.254"
        try rejects("非直连网关") { try make(["10.0.0.1"]) }
        network.interfaces.removeLast()
        try rejects("缺少有线网卡") { try make(["10.0.0.1"]) }
    }

    static func inspect() throws {
        let n = NetworkDiscovery.snapshot()
        guard let wifi = n.wifiInterfaces.first(where: \.isUp),
              let lan = n.ethernetInterfaces.first(where: \.isUp) else {
            throw Problem("请连接 Wi-Fi 和有线网卡后重试。")
        }
        let profile = Profile(wifi: wifi.name, lan: lan.name, rules: [RouteRule(target: "10.20.0.0/16")])
        let preview = try Planner.prepare(profile)
        print("只读预览，未修改网络。")
        print("默认网卡 \(preview.network.defaultInterface ?? "未知")，公网样本 \(preview.network.internetInterface ?? "未知")")
        print("有线网卡 \(profile.lan)，网关 \(preview.session.gateway)")
        print("服务顺序调整 \(preview.session.order == nil ? "无" : "有")，代理调整 \(preview.session.proxy == nil ? "无" : "有")")
        for rule in profile.enabled {
            let current = rule.block.flatMap { NetworkDiscovery.route(preview.session.samples[rule.target] ?? $0.probe)?.interface } ?? "未知"
            print("\(rule.target)　当前样本 \(current)　计划 \(preview.details[rule.target] ?? "未知")")
        }
        print("计划新增 \(preview.session.owned.count) 条路由。")
        for message in preview.warnings { print(message) }
    }
}
