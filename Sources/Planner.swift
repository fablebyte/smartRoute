import Foundation

struct Inspection {
    var network = NetworkSnapshot()
    var access = ProxyStatus()
    var proxy: Bool { access.enabled }
    var routes: [String:String] = [:]
    var tests: [String:String] = [:]
    var warnings: [String] = []
    var drift = false
    var time: Date?
    static func read(_ settings: Settings, dns: Bool) -> Self {
        let n = NetworkDiscovery.snapshot()
        let p = settings.session?.profile ?? settings.draft
        var out = Self(network: n, access: ProxyStatus.read())
        if let active = settings.session {
            if active.pending { out.warnings.append("上次操作未完成，请先恢复系统设置。") }
            if n.device(p.lan)?.address != active.wiredAddress || n.device(p.lan)?.gateway != active.gateway {
                out.warnings.append("有线网络已变化，请停止分流并重新检查网关。")
            }
            if n.device(p.wifi)?.isUp != true {
                out.warnings.append("Wi‑Fi 已断开，系统可能切到有线网络。")
            } else if !active.wirelessAddress.isEmpty && n.device(p.wifi)?.address != active.wirelessAddress {
                out.warnings.append("Wi‑Fi 地址已变化，请停止分流并重新核对热点网段。")
            }
            if n.defaultInterface != p.wifi && n.defaultInterface?.hasPrefix("utun") != true { out.warnings.append("默认出口已变化，请检查 Wi‑Fi 顺序。") }
            if let rows = try? TableRow.read() {
                let lost = active.owned.filter { spec in !rows.contains { $0.matches(spec) } }
                if !lost.isEmpty { out.warnings.append("\(lost.count) 条路由已失效，请停止后重新启用。") }
            } else { out.warnings.append("暂时无法读取路由表。") }
            if let c = active.proxy, (try? Planner.exceptions(active.proxyService)) != c.after {
                out.warnings.append("系统代理例外发生变化，请在网络设置中核对。")
            }
        }
        for r in p.enabled {
            var probes = r.block.map { [settings.session?.samples[r.target] ?? $0.probe] } ?? settings.session?.resolved[r.target] ?? []
            if r.block == nil && dns && settings.session != nil {
                let now = (try? Resolver.addresses(r.target)) ?? []
                if now != probes { out.drift = true }
            }
            if probes.isEmpty { continue }
            probes = Array(Set(probes)).sorted()
            out.tests[r.target] = probes.joined(separator: "、")
            let devices = Set(probes.map { NetworkDiscovery.route($0)?.interface ?? "未知" })
            out.routes[r.target] = devices.sorted().joined(separator: " / ")
        }
        if settings.session != nil && out.routes.values.contains(where: { $0 != p.lan }) {
            out.warnings.append("内网样本未全部命中有线网卡，请检查 VPN 策略。")
        }
        out.time = Date()
        return out
    }
}

struct Preview {
    var session: Session
    var network: NetworkSnapshot
    var details: [String:String]
    var warnings: [String]
}

enum Planner {
    static func exceptions(_ service: String) throws -> [String] {
        guard let s = ProcessRunner.output("/usr/sbin/networksetup", ["-getproxybypassdomains", service]),
              !s.contains("** Error") && !s.contains("AuthorizationCreate") else { throw Problem("无法读取 Wi‑Fi 代理例外。") }
        if s.hasPrefix("There aren't any") || s.isEmpty { return [] }
        return s.components(separatedBy: .newlines).filter { !$0.isEmpty }
    }
    static func prepare(_ p: Profile) throws -> Preview {
        let n = NetworkDiscovery.snapshot()
        guard let wired = n.device(p.lan), let gateway = wired.gateway,
              NetworkDiscovery.route(gateway)?.interface == p.lan else {
            throw Problem("有线网关没有直连所选网卡。请确认网线、网关和 VPN 策略。")
        }
        let exceptions = try p.proxyExceptions ? Self.exceptions(n.device(p.wifi)?.title ?? "") : []
        return try build(p, n, TableRow.read(), exceptions, Resolver.addresses)
    }
    static func build(_ p: Profile, _ n: NetworkSnapshot, _ rows: [TableRow], _ exceptions: [String],
                      _ resolve: (String) throws -> [String]) throws -> Preview {
        guard let wifi = n.device(p.wifi), let wired = n.device(p.lan),
              wifi.kind == .wifi, wired.kind == .ethernet, wired.isUp, wifi.isUp,
              let wlan = wifi.subnet, let wirelessIP = wifi.address, let subnet = wired.subnet, let ip = wired.address,
              let gateway = wired.gateway, let hop = Block(gateway), hop.bits == 32, hop.safe,
              subnet.contains(hop), !subnet.overlaps(wlan), let wifiName = wifi.serviceName,
              let lanName = wired.serviceName, let w = n.serviceOrder.firstIndex(of: wifiName),
              n.serviceOrder.contains(lanName), wifi.gateway != nil
        else { throw Problem("请确认 Wi‑Fi 和有线接口同时在线、网段不重叠，且均已配置 IPv4 网关。") }
        guard !p.enabled.isEmpty else { throw Problem("请至少选中一条内网规则。") }
        var session = Session(profile: p, proxyService: wifiName, wiredAddress: ip, gateway: gateway, wirelessAddress: wirelessIP)
        var messages: [String] = []
        var details: [String:String] = [:]
        if w != 0 {
            // Move Wi-Fi ahead of physical links only. Leave VPN and unknown service slots intact.
            let physical = Set(n.interfaces.filter { $0.kind == .wifi || $0.kind == .ethernet }.compactMap(\.serviceName))
            var order = n.serviceOrder
            let indices = order.indices.filter { physical.contains(order[$0]) }
            let names = [wifiName] + indices.map { order[$0] }.filter { $0 != wifiName }
            for (idx,name) in zip(indices,names) { order[idx] = name }
            if order != n.serviceOrder { session.order = Change(before: n.serviceOrder, after: order) }
        }
        var all: Set<Block> = []
        var skip: Set<Block> = []
        var proxy = exceptions
        var mapped = [String:[Block]]()
        for r in p.enabled {
            guard try RouteRule.normalized(r.target) == r.target else { throw Problem("请重新编辑 \(r.target)。") }
            var blocks = [Block]()
            if let b = r.block { blocks = [b] } else {
                let answers = try resolve(r.target)
                guard !answers.isEmpty else { throw Problem("\(r.target) 没有 IPv4 解析结果。") }
                session.resolved[r.target] = answers
                blocks = try answers.map {
                    guard let b = Block($0), b.safe, b.bits == 32,
                          !Block("198.18.0.0/15")!.contains(b) else { throw Problem("\(r.target) 返回保留或代理虚拟地址 \($0)，请改用内网真实 IP。") }
                    return b
                }
            }
            if !proxy.contains(r.target) { proxy.append(r.target) }
            for b in blocks {
                if wlan.contains(b) {
                    throw Problem("\(b.label) 与 Wi‑Fi 直连网段冲突，请调整规则。")
                }
                if b.contains(wlan) { messages.append("\(wlan.label) 仍由 Wi‑Fi 直连。") }
                let exceptions = rows.filter { !$0.scoped && $0.device.hasPrefix("utun") && b.contains($0.block) && $0.block.bits > b.bits }
                if let conflict = exceptions.first {
                    messages.append("\(conflict.block.label) 将继续优先使用 \(conflict.device)。")
                }
                if r.block != nil {
                    guard let sample = b.probe(excluding: [wlan] + exceptions.map(\.block)) else {
                        throw Problem("\(b.label) 的可检查地址均由 Wi‑Fi 或 VPN 优先处理，请缩小或调整网段。")
                    }
                    session.samples[r.target] = sample
                }
                let exact = rows.filter { !$0.scoped && $0.block == b }
                if !exact.isEmpty {
                    guard exact.allSatisfy({ $0.device == p.lan && !$0.flags.contains("B") && !$0.flags.contains("R") }) else {
                        throw Problem("\(b.label) 已有同范围路由，当前接口为 \(exact[0].device)。已保留原路由，请先核对。")
                    }
                    skip.insert(b)
                    continue
                }
                if subnet.contains(b) { skip.insert(b); continue }
                all.insert(b)
            }
            mapped[r.target] = blocks
        }
        // Keep each explicitly supplied prefix to retain its priority over other, more specific routes.
        session.owned = all.sorted().map { RouteSpec(target: $0.label, gateway: gateway, device: p.lan) }
        if p.proxyExceptions && proxy != exceptions { session.proxy = Change(before: exceptions, after: proxy) }
        for (s,items) in mapped {
            if session.resolved[s] != nil { details[s] = items.map(\.label).joined(separator: "、") }
            else if items.allSatisfy({ skip.contains($0) }) { details[s] = "已由有线网络处理" }
            else { details[s] = "经 \(gateway)" }
        }
        let count = all.filter { !$0.isPrivate && $0.bits < 32 }.count
        if count > 0 { messages.append("\(count) 个网段包含公网地址，整个网段都将使用公司网关。") }
        if n.vpnActive { messages.append("保留现有 IPv4 隧道。VPN 或应用代理可能优先处理流量。") }
        return Preview(session: session, network: n, details: details, warnings: messages)
    }
}
