import Foundation
import SystemConfiguration

/// Only keep labels and local ports. A disabled PAC URL can linger in macOS
/// network preferences. A working local HTTP endpoint says nothing about login.
struct ProxyStatus {
    var clash = ClashStatus()
    var checked = false
    var systemKnown = false
    var manual: [String] = []
    var viaClash = false
    var mixedManual = false
    var pac = false
    var easyPAC = false
    var discovery = false
    var easyService = false

    var enabled: Bool { !manual.isEmpty || pac || discovery }
    var mixed: Bool { mixedManual || ((!manual.isEmpty && (pac || discovery)) || (pac && discovery)) }
    var system: String {
        guard checked, systemKnown else { return "—" }
        if mixed { return "多种代理并用" }
        if easyPAC { return "EasyConnect PAC" }
        if pac { return "其他 PAC" }
        if discovery { return "自动发现" }
        if viaClash, let port = clash.port { return "Clash · \(port)" }
        return manual.isEmpty ? "已关闭" : "手动代理"
    }
    var easyState: String {
        guard checked else { return "—" }
        if !systemKnown { return easyService ? "服务在线 · 设置未知" : "状态未知" }
        if easyPAC { return easyService ? "已启用" : "已启用 · 服务无响应" }
        return easyService ? "服务在线 · 未启用" : "未启用"
    }
    var warning: String? {
        if easyPAC && !easyService { return "系统已启用 EasyConnect PAC，但本地服务无响应。请检查 aliyun-vpn。" }
        if mixed { return "检测到多种系统代理设置，请在详情中核对各协议和 PAC。" }
        return nil
    }
    var hint: String? {
        if let warning { return warning }
        if easyPAC && clash.core {
            return "系统已启用 EasyConnect PAC。外网是否使用 Clash 取决于 PAC 规则。"
        }
        if easyService && !easyPAC && systemKnown {
            return "EasyConnect 的本地服务在线，系统未启用它的 PAC。"
        }
        if viaClash { return "系统代理指向 Clash。应用实际出口取决于当前代理模式和规则。" }
        if enabled { return "启用代理的应用可能使用不同的出口。" }
        return nil
    }
    static func read() -> Self {
        let clash = ClashStatus.read()
        let health = ProcessRunner.output("/usr/bin/curl", ["-q", "--silent", "--fail",
            "--max-time", "0.7", "--max-filesize", "1024", "--noproxy", "*",
            "http://127.0.0.1:61900/api/health"])
        return parse(SCDynamicStoreCopyProxies(nil) as? [String:Any], clash: clash, health: health)
    }
    static func parse(_ info: [String:Any]?, clash: ClashStatus, health: String?) -> Self {
        var result = Self(clash: clash, checked: true)
        if let health, let response = try? JSONDecoder().decode([String:String].self, from: Data(health.utf8)) {
            result.easyService = response["status"] == "ok"
        }
        guard let info else { return result }
        result.systemKnown = true
        func active(_ key: String) -> Bool { (info[key] as? NSNumber)?.boolValue == true }
        result.pac = active("ProxyAutoConfigEnable")
        result.discovery = active("ProxyAutoDiscoveryEnable")
        if result.pac, let address = info["ProxyAutoConfigURLString"] as? String,
           let url = URLComponents(string: address), url.scheme?.lowercased() == "http",
           let host = url.host?.lowercased(), ["127.0.0.1", "localhost"].contains(host),
           url.user == nil, url.password == nil, url.port == 61900, url.path == "/proxy.pac" {
            result.easyPAC = true
        }
        var matched = 0
        for proto in ["HTTP", "HTTPS", "SOCKS"] where active(proto + "Enable") {
            let host = (info[proto + "Proxy"] as? String)?.lowercased() ?? ""
            let port = (info[proto + "Port"] as? NSNumber)?.intValue ?? 0
            let local = ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host)
            var label = local ? "本机" : "其他"
            if local, clash.core, let mixed = clash.port, port == mixed {
                matched += 1
                label = "Clash"
            }
            let suffix = local && (1...65535).contains(port) ? " \(port)" : ""
            result.manual.append("\(proto)  \(label)\(suffix)")
        }
        result.viaClash = matched > 0 && matched == result.manual.count
        result.mixedManual = matched > 0 && !result.viaClash
        return result
    }
}

extension ClashStatus {
    var state: String {
        guard core else { return running ? "运行中 · 内核未知" : "未检测到" }
        let modeName: String
        switch mode {
        case "rule": modeName = "规则"
        case "global": modeName = "全局"
        case "direct": modeName = "直连"
        default: modeName = "模式未知"
        }
        return (running ? "运行中" : "仅检测到内核") + " · " + modeName
    }
    var tunState: String { tun.map { $0 ? "已开启" : "已关闭" } ?? "未知" }
    var selection: String { node ?? routeHint ?? "—" }
}
