import Foundation

@main struct ProxyStatusTests {
    static func main() {
        var count = 0
        func check(_ success: Bool, _ line: Int = #line) {
            if !success { fatalError("第 \(line) 行代理测试失败") }
            count += 1
        }
        let clash = ClashStatus(running: true, core: true, tun: false, mode: "rule", port: 7897)
        let url = "http://127.0.0.1:61900/proxy.pac"
        let ok = #"{"status":"ok"}"#
        var info: [String:Any] = ["ProxyAutoConfigURLString":url, "ProxyAutoConfigEnable":0]
        func read(_ health: String? = ok) -> ProxyStatus { ProxyStatus.parse(info, clash: clash, health: health) }
        check(!read().enabled && read().easyService && !read().easyPAC)
        check(read().easyState.contains("未启用"))
        check(!read("not ok").easyService)
        check(!read(nil).easyService)
        check(ProxyStatus.parse(nil, clash: clash, health: ok).system == "—")
        info["ProxyAutoConfigEnable"] = 1
        check(read().easyPAC && read().system == "EasyConnect PAC")
        check(read(nil).warning != nil)
        for wrong in ["http://localhost:61900/other", "http://127.0.0.1.example.org:61900/proxy.pac",
                      "http://127.0.0.1:61901/proxy.pac", "http://user@localhost:61900/proxy.pac"] {
            info["ProxyAutoConfigURLString"] = wrong
            check(!read().easyPAC && read().system == "其他 PAC")
        }
        info["ProxyAutoConfigURLString"] = url
        for key in ["HTTP","HTTPS","SOCKS"] {
            info[key + "Enable"] = 1
            info[key + "Port"] = 7897
            info[key + "Proxy"] = "127.0.0.1"
        }
        check(read().warning != nil && read().mixed && read().manual.count == 3)
        info["ProxyAutoConfigEnable"] = 0
        check(read().viaClash && read().system == "Clash · 7897" && !read().easyPAC)
        check(read().clash.tunState == "已关闭" && read().clash.state == "运行中 · 规则")
        check(!ProxyStatus.parse(info, clash: ClashStatus(running:true), health:ok).viaClash)
        info["SOCKSProxy"] = "example.org"
        check(read().mixed && !read().viaClash && !read().manual.joined().contains("example.org"))
        info["SOCKSEnable"] = 0
        check(read().viaClash && read().manual.count == 2)
        info = ["ProxyAutoDiscoveryEnable":1]
        check(read().enabled && read().system == "自动发现")
        info = ["HTTPSEnable":1, "HTTPSProxy":"localhost", "HTTPSPort":7898]
        check(read().system == "手动代理" && !read().viaClash)
        print("通过 \(count) 项系统代理与 PAC 离线检查。")
    }
}
