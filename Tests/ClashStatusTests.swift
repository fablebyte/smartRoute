import Foundation

// Synthetic replies only. Never launch curl or read the user's controller.
@main
struct ClashStatusTests {
    static func main() {
        var count = 0
        func check(_ passed: Bool, _ title: String, line: UInt = #line) {
            guard passed else {
                FileHandle.standardError.write(Data("ClashStatusTests.swift 第 \(line) 行检查失败，\(title)\n".utf8))
                exit(1)
            }
            count += 1
        }
        let rules = #"{"mode":"rule","mixed-port":7897,"tun":{"enable":false}}"#
        let all = #"{"mode":"Global","tun":{"enable":true}}"#
        let unordered = #"""
        {"proxies":[{"type":"Fallback","name":"故障转移","now":"HK"},
                    {"type":"Selector","name":"GLOBAL","now":"DIRECT"},
                    {"type":"URLTest","name":"自动选择","now":"HK"},
                    {"type":"Selector","name":"示例组","now":"🇯🇵 示例节点"}]}
        """#
        let rule = ClashStatus.parse(running: true, config: rules, groups: unordered)
        check(rule.running && rule.core && rule.mode == "rule", "应用和内核均在运行")
        check(rule.tun == false && rule.port == 7897, "关闭 TUN 仍可使用代理端口")
        check(rule.group == "示例组" && rule.node == "🇯🇵 示例节点", "规则模式忽略 GLOBAL 和自动组的顺序")
        let global = ClashStatus.parse(running: false, config: all, groups: unordered)
        check(!global.running && global.core && global.tun == true, "应用未运行，内核仍可用")
        check(global.group == "GLOBAL" && global.node == nil && global.routeHint == "直连", "全局直连")
        let nested = #"""
        {"proxies":[{"type":"Selector","name":"GLOBAL","now":"策略"},
                    {"type":"Selector","name":"策略","now":"自动"},
                    {"type":"URLTest","name":"自动","now":"JP"}]}
        """#
        check(ClashStatus.parse(running: true, config: all, groups: nested).node == "JP", "全局模式多级选择")
        check(ClashStatus.parse(running: true, config: rules, groups: nested).node == "JP", "规则模式多级选择")
        let cycle = nested.replacingOccurrences(of: "JP", with: "策略")
        check(ClashStatus.parse(running: true, config: rules, groups: cycle).node == nil, "组循环")
        let balance = nested.replacingOccurrences(of: "URLTest", with: "LoadBalance")
        let lb = ClashStatus.parse(running: true, config: rules, groups: balance)
        check(lb.node == nil && lb.routeHint == "负载均衡", "负载均衡没有固定节点")
        let multiple = nested.replacingOccurrences(of: "URLTest", with: "Selector")
        let ambiguous = ClashStatus.parse(running: true, config: rules, groups: multiple)
        check(ambiguous.group == nil && ambiguous.node == nil && ambiguous.routeHint == "按规则分组", "多选择组")
        let missing = ClashStatus.parse(running: true, config: #"{"mode":"rule"}"#, groups: nil)
        check(missing.core && missing.tun == nil && missing.port == nil && missing.node == nil, "缺失数据保持未知")
        check(ClashStatus.parse(running: true, config: rules, groups: "bad").node == nil, "异常分组答复")
        var reads = 0
        func groups() -> String { reads += 1; return unordered }
        for port in [-1, 0, 65536] {
            let config = "{\"mixed-port\":\(port)}"
            check(ClashStatus.parse(running: true, config: config, groups: groups()).port == nil, "无效端口")
        }
        for config: String? in [nil, "", "{", "{}", #"{"message":"Unavailable"}"#] {
            let status = ClashStatus.parse(running: true, config: config, groups: groups())
            check(status.running && !status.core && status.tun == nil, "无法确认内核状态")
        }
        let direct = ClashStatus.parse(running: true, config: #"{"mode":"direct"}"#, groups: groups())
        check(direct.routeHint == "全部直连" && direct.node == nil, "直连模式")
        check(reads == 0, "不需要分组时跳过查询")
        for unsafe in ["  ", "https://example.invalid", #"abc\ndef"#] {
            let raw = nested.replacingOccurrences(of: "JP", with: unsafe)
            check(ClashStatus.parse(running: true, config: rules, groups: raw).node == nil, "忽略不安全的节点名称")
        }
        print("通过 \(count) 项 Clash 状态离线检查。")
    }
}
