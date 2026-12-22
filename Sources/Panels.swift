import SwiftUI

private extension View {
    func sheetBody() -> some View {
        self.padding(26).frame(width: 552, alignment: .leading)
            .background(Color.fog).foregroundStyle(Color.ink).tint(Color.sea)
            .environment(\.colorScheme,.light)
    }
    func sheetNote(_ color: Color = .info) -> some View {
        self.font(.system(size: 13)).lineSpacing(3).foregroundStyle(color)
            .fixedSize(horizontal:false,vertical:true)
    }
}
struct PreviewView: View {
    let plan: Preview
    let proxy: Bool
    var apply: () -> Void
    @Environment(\.dismiss) private var dismiss
    private var s: Session { plan.session }
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Text("确认分流设置").font(.system(size: 22,weight:.semibold))
            Text("外网优先使用 Wi‑Fi（\(s.profile.wifi)），内网经有线网卡（\(s.profile.lan)）。").sheetNote()
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    VStack(alignment:.leading,spacing: 11) {
                        HStack {
                            Text("内网目标").fontWeight(.semibold)
                            Spacer()
                            Text("新增 \(s.owned.count) 条路由").foregroundStyle(Color.sea)
                        }
                        Divider()
                        ForEach(s.profile.enabled) { r in
                            HStack(alignment:.top, spacing: 20) {
                                Text(r.target).font(.system(size:13, design:.monospaced))
                                Spacer(minLength:0)
                                Text(plan.details[r.target] ?? "").foregroundStyle(Color.info)
                                    .multilineTextAlignment(.trailing).monospacedDigit()
                            }
                        }
                    }.padding(16).background(.white,in:RoundedRectangle(cornerRadius:12)).textSelection(.enabled)
                    VStack(alignment: .leading, spacing: 7) {
                        Label(s.order == nil ? "保留当前网络服务顺序" : "将 Wi‑Fi 调至物理网卡首位",systemImage:"list.bullet")
                        Label(s.proxy == nil ? "保留系统代理设置" : "将选中目标追加到 Wi‑Fi 代理例外",systemImage:"arrow.triangle.swap")
                        if !s.resolved.isEmpty { Label("使用当前 DNS 返回的 IPv4 地址。解析变化时将提醒你。",systemImage:"globe") }
                    }.sheetNote()
                    VStack(alignment:.leading,spacing:7) {
                        ForEach(Array(plan.warnings.enumerated()), id:\.offset) { _, text in
                            Label(text, systemImage:"exclamationmark.circle").sheetNote(.sand)
                        }
                        if proxy && !s.profile.proxyExceptions {
                            Label("系统代理开启中。若浏览器仍走代理，可返回「网卡与代理」设置例外。",systemImage:"info.circle").sheetNote(.sand)
                        }
                    }
                }.padding(.trailing, 4)
            }.frame(height: min(362, CGFloat(247 + s.profile.enabled.count * 26)))
            Divider()
            HStack {
                Text("更改网络设置时将请求管理员授权。").sheetNote()
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("启用分流") { apply() }.buttonStyle(.borderedProminent)
            }.controlSize(.large)
        }.sheetBody()
    }
}

private struct StatusRowStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 15) {
            configuration.label.fixedSize()
            Spacer(minLength: 0)
            configuration.content.multilineTextAlignment(.trailing)
        }.frame(maxWidth: .infinity)
    }
}

struct DetailView: View {
    @ObservedObject var service: RoutingService
    @Environment(\.dismiss) private var dismiss
    @State private var testing = false
    @State private var test: GitHubProbe?
    @State private var testedAt: Date?
    var body: some View {
        let n = service.network
        let a = service.access
        let c = a.clash
        VStack(alignment:.leading, spacing: 14) {
            HStack {
                Text("本机网络详情").font(.system(size: 22,weight:.semibold))
                Spacer()
                Button { service.refresh() } label: { Label("刷新",systemImage:"arrow.clockwise") }
                    .buttonStyle(ActionStyle(compact:true)).disabled(service.reading || !service.busy.isEmpty)
            }
            githubCard
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    if let issue = service.issue { Text(issue).sheetNote(.sand) }
                    if let warning = a.warning { Text(warning).sheetNote(.sand) }
                    VStack(alignment:.leading, spacing:9) {
                        LabeledContent("系统代理",value:a.system).fontWeight(.semibold)
                        if !a.manual.isEmpty {
                            Text(a.manual.joined(separator:"   ·   ")).sheetNote()
                        }
                        if a.pac || a.discovery {
                            LabeledContent("自动配置",value:[a.pac ? (a.easyPAC ? "EasyConnect PAC" : "其他 PAC") : "", a.discovery ? "自动发现" : ""].filter{!$0.isEmpty}.joined(separator:"、"))
                        }
                        if let change = service.lastProxyChange { Text("上次变化  " + change).sheetNote() }
                        Divider()
                        LabeledContent("EasyConnect 本地服务",value:!a.checked ? "—" : a.easyService ? "在线 · 61900" : "未检测到响应")
                        LabeledContent("EasyConnect PAC",value:!a.systemKnown ? "未知" : a.easyPAC ? "系统已启用" : "系统未启用")
                        if a.easyService && !a.easyPAC && a.systemKnown {
                            Text("本地 PAC 服务正在运行，系统未选用它。请在 EasyConnect 中确认 VPN 登录状态。").sheetNote()
                        } else {
                            Text("PAC 只决定使用系统代理的应用如何选择出口。请在 EasyConnect 中确认 VPN 登录状态。").sheetNote()
                        }
                    }.detailCard()
                    VStack(alignment:.leading,spacing:9) {
                        LabeledContent("Clash Verge",value:a.checked ? c.state : "—").fontWeight(.semibold)
                        LabeledContent("Clash TUN",value:c.tunState)
                        LabeledContent("代理组",value:c.group ?? "—")
                        LabeledContent("所选节点",value:c.selection)
                        Text("TUN 关闭时，系统代理仍可把请求交给 Clash。实际使用的节点取决于各网站命中的规则。").sheetNote()
                    }.detailCard()
                    VStack(alignment:.leading,spacing:9) {
                        LabeledContent("Tgent 客户端",value:service.tgentState).fontWeight(.semibold)
                        LabeledContent("IPv4 隧道接口",value:n.vpnActive ? n.tunnelNames.joined(separator:"、") : "未发现")
                        Text("utun 是系统隧道接口。接口名无法确认所属应用，客户端进程也无法证明 VPN 已连接。").sheetNote()
                        Divider()
                        LabeledContent("默认网关",value:"\(n.defaultGateway ?? "未知")    \(n.defaultInterface ?? "")")
                        LabeledContent("公网样本  1.1.1.1",value:n.internetInterface ?? "未知")
                        LabeledContent("有线直连网段",value:n.device(service.profile.lan)?.subnet?.label ?? "未知")
                        LabeledContent("本次添加的路由",value:"\(service.settings.session?.owned.count ?? 0) 条")
                        Text("路由抽查只读 IPv4 路由表。代理、VPN 和 IPv6 可能让应用使用不同的路径。").sheetNote()
                    }.detailCard()
                }.padding(.trailing, 5).labeledContentStyle(StatusRowStyle()).textSelection(.enabled)
            }.frame(height:355)
            HStack {
                Text("每 20 秒检查路由，代理变化时自动刷新。").sheetNote()
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction).controlSize(.large)
            }
        }.sheetBody()
    }
    var githubCard: some View {
        HStack(spacing:12) {
            VStack(alignment:.leading,spacing:6) {
                HStack {
                    Text("GitHub 连通性").fontWeight(.semibold)
                    if let testedAt {
                        Text(testedAt.formatted(.dateTime.hour().minute().second())).font(.caption).foregroundStyle(Color.info)
                    }
                }
                if let test {
                    Text(test.summary).fontWeight(.medium).foregroundStyle(test.succeeded ? Color.sea : Color.sand)
                    Text(test.detail).sheetNote()
                } else {
                    Text(testing ? "正在通过系统网络请求 github.com…" : "点击后请求 github.com，检查代理和响应时间。").sheetNote()
                }
            }
            Spacer(minLength:0)
            if testing {
                ProgressView().controlSize(.small).frame(width:76)
            } else {
                Button(test == nil ? "检测 GitHub" : "重新检测") {
                    testing = true
                    test = nil
                    testedAt = nil
                    service.refresh()
                    Task {
                        test = await GitHubProbe.run()
                        testedAt = Date()
                        testing = false
                    }
                }.buttonStyle(ActionStyle(primary:true,compact:true))
            }
        }.detailCard()
    }
}

private extension View {
    func detailCard() -> some View {
        self.font(.system(size:13.5)).monospacedDigit().padding(15)
            .frame(maxWidth:.infinity,alignment:.leading)
            .background(.white,in:RoundedRectangle(cornerRadius:12))
    }
}

struct QueryView: View {
    @ObservedObject var service: RoutingService
    @Environment(\.dismiss) private var dismiss
    @State private var input: String
    @State private var checking = false
    @State private var message: String?
    @State private var results = [String]()
    init(initial: String, service: RoutingService) {
        self.service = service
        _input = State(initialValue:initial)
    }
    var body: some View {
        VStack(alignment:.leading, spacing: 17) {
            Text("查询地址出口").font(.system(size: 22,weight:.semibold))
            Text("按当前路由表查询。域名会通过系统 DNS 解析，网段会选取一个样本。").sheetNote()
            HStack(spacing: 9) {
                TextField("IP、网段或完整域名",text:$input).textFieldStyle(.plain)
                    .padding(11).background(.white,in:RoundedRectangle(cornerRadius: 9))
                    .onSubmit { run() }.disabled(checking)
                Button("查询") { run() }.buttonStyle(ActionStyle(primary:true)).disabled(checking || input.isEmpty)
            }
            if checking { ProgressView("查询中…").controlSize(.small) }
            if let message { Text(message).sheetNote(.sand) }
            if !results.isEmpty && !checking {
                ScrollView {
                    VStack(alignment:.leading,spacing:12) {
                        ForEach(results,id:\.self) { s in
                            Text(s).font(.system(size:13.5,weight:.medium)).monospacedDigit().textSelection(.enabled)
                                .frame(maxWidth:.infinity,alignment:.leading)
                        }
                    }.padding(16)
                }.frame(height:min(185,CGFloat(37+results.count*28))).background(.white,in:RoundedRectangle(cornerRadius:12))
            }
            Text("此查询只检查 IPv4 路由。代理和 VPN 可能改变实际流量路径，查询结果不能证明业务服务可用。").sheetNote()
            HStack { Spacer(); Button("完成") { dismiss() }.keyboardShortcut(.cancelAction).controlSize(.large) }
        }.sheetBody().onAppear { if !input.isEmpty { run() } }
            .onChange(of: input) { _,_ in results = []; message = nil }
    }
    func run() {
        guard !checking else { return }
        checking = true
        results = []; message = nil
        let s = input
        let p = service.profile
        Task {
            defer { checking = false }
            do {
                results = try await Task.detached { () throws -> [String] in
                    let target = try RouteRule.normalized(s)
                    let ips = try Block(target).map { [$0.probe] } ?? Resolver.addresses(target)
                    return ips.map { ip in
                        guard let route = NetworkDiscovery.route(ip) else { return "\(ip)    无可用路由" }
                        let dev = route.interface
                        let type = dev == p.lan ? "有线" : dev == p.wifi ? "Wi‑Fi" : dev.hasPrefix("utun") ? "隧道" : "系统"
                        return "\(ip)     →     \(type)   \(dev)     ·     \(route.gateway ?? "直连")"
                    }
                }.value
            } catch { message = error.localizedDescription }
        }
    }
}
