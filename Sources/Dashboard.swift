import SwiftUI

extension Color {
    init(_ rgb: Int) {
        self.init(red: Double(rgb >> 16 & 255) / 255, green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
    }
    static let ink = Color(0x123B40), fog = Color(0xF2F6F6), info = Color(0x546E73)
    static let sea = Color(0x067769), mintLine = Color(0x6AEDD0), wireLine = Color(0xFFBF79)
    static let sand = Color(0x965316)
}

struct ActionStyle: ButtonStyle {
    var primary = false
    var compact = false
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: compact ? 13 : 14, weight: .semibold))
            .padding(.horizontal, compact ? 13 : 18).frame(height: compact ? 32 : 37)
            .foregroundStyle(primary ? Color.white : .ink)
            .background(primary ? Color.sea : .white, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.ink.opacity(primary ? 0 : 0.14)))
            .opacity(enabled ? configuration.isPressed ? 0.67 : 1 : 0.46)
    }
}

struct Fork: View {
    let wireless: Bool
    let wired: Bool
    var body: some View {
        Canvas { ctx,size in
            let m = size.height/2, w = size.width
            for (up, color, active) in [(true, Color.mintLine, wireless), (false, .wireLine, wired)] {
                let y = m + (up ? -35 : 35)
                var p = Path()
                p.move(to: .init(x: 0, y: m))
                p.addLine(to: .init(x: w*0.18, y: m))
                p.addCurve(to: CGPoint(x: w*0.79, y: y), control1: .init(x:w*0.47,y:m), control2: .init(x:w*0.46,y:y))
                p.addLine(to: .init(x:w,y:y))
                let c = active ? color : .white.opacity(0.4)
                ctx.stroke(p,with: .color(c.opacity(0.08)),lineWidth: 8)
                ctx.stroke(p,with: .color(c),style: StrokeStyle(lineWidth: 2.2, lineCap: .round, dash: active ? [] : [4,5]))
                ctx.fill(Path(ellipseIn: CGRect(x:w*0.79-3,y:y-3,width:6,height:6)),with:.color(c))
            }
            ctx.fill(Path(ellipseIn: CGRect(x:w*0.18-3.5,y:m-3.5,width:7,height:7)),with:.color(.white))
        }.frame(minWidth: 64, idealWidth: 106, maxWidth: 185).accessibilityHidden(true)
    }
}

struct NetworkMap: View {
    @ObservedObject var service: RoutingService
    var n: NetworkSnapshot { service.network }
    var wifi: NetworkInterfaceInfo? { n.device(service.profile.wifi) }
    var lan: NetworkInterfaceInfo? { n.device(service.profile.lan) }
    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: "desktopcomputer")
                .font(.system(size: 30, weight: .medium))
                .frame(width: 64, height: 64)
                .background(.white.opacity(0.11), in: RoundedRectangle(cornerRadius: 19))
                .overlay(RoundedRectangle(cornerRadius: 19).strokeBorder(.white.opacity(0.19)))
                .accessibilityLabel("本机")
            Fork(wireless: wifi?.isUp == true, wired: lan?.isUp == true)
            VStack(spacing: 18) {
                lane(wifi, true)
                lane(lan, false)
            }
            .frame(minWidth: 350, maxWidth: 465)
            Rectangle().fill(.white.opacity(0.16)).frame(width: 1, height: 124).padding(.horizontal, 20)
            VStack(alignment: .leading, spacing: 6) {
                let access = service.access
                let clash = access.clash
                reading("shield.lefthalf.filled", "Tgent 客户端", service.tgentState)
                    .help("仅检查 Tgent 应用是否在运行。登录状态请在 Tgent 中查看。")
                reading("network", "Clash Verge", access.checked ? clash.state : "—")
                reading("arrow.triangle.swap", "系统代理", access.system)
                reading("point.3.connected.trianglepath.dotted", "Clash TUN", access.checked ? clash.tunState : "—")
                reading("location.circle", "所选节点", clash.selection)
                    .help("Clash 选中的节点。每个网站仍按实际规则选择出口。")
                reading("doc.text", "EasyConnect PAC", access.easyState)
            }.frame(minWidth: 260, maxWidth: 304)
        }.padding(.horizontal, 28).frame(maxWidth: .infinity).frame(height: 162)
            .foregroundStyle(.white)
            .background {
                ZStack {
                    LinearGradient(colors: [Color(0x15383F), Color(0x12484A), Color(0x123C42)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Canvas { context, size in
                        for x in stride(from: 12.0, to: size.width*0.35, by: 14.0) {
                            for y in stride(from: 10.0, to: size.height, by: 14.0) {
                                let rect = CGRect(x:x,y:y,width:1.5,height:1.5)
                                context.fill(Path(ellipseIn: rect), with: .color(.white.opacity(0.16 * (1 - x / (size.width*0.35)))))
                            }
                        }
                    }
                }.clipShape(RoundedRectangle(cornerRadius: 19, style: .continuous))
            }
    }
    func reading(_ symbol: String,_ title: String,_ s: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: symbol).frame(width: 16)
            Text(title).fixedSize()
            Spacer(minLength: 0)
            Text(s).foregroundStyle(.white).fontWeight(.medium).lineLimit(1).truncationMode(.middle).minimumScaleFactor(0.9).help(s)
        }.font(.system(size: 12.5)).foregroundStyle(Color(0xC1DDD9)).frame(height: 16)
    }
    func lane(_ device: NetworkInterfaceInfo?,_ wireless: Bool) -> some View {
        let color: Color = wireless ? .mintLine : .wireLine
        return HStack(spacing: 14) {
            Image(systemName: wireless ? "wifi" : "cable.connector.horizontal")
                .font(.system(size: 21, weight: .semibold))
                .frame(width: 44, height: 44)
                .foregroundStyle(color)
                .background(color.opacity(0.11), in: Circle())
                .overlay(Circle().strokeBorder(color.opacity(0.38)))
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 10) {
                    Text(wireless ? "外网  Wi‑Fi" : "内网  以太网").font(.system(size: 16, weight: .semibold))
                    Text(device?.name ?? "—").font(.system(size: 13, weight: .medium, design: .monospaced))
                        .foregroundStyle(color)
                    if device?.isUp != true { Text("未连接").font(.caption).foregroundStyle(Color.wireLine) }
                }
                HStack(spacing: 12) {
                    Text(device?.address ?? "等待地址").monospacedDigit()
                    Text("网关  \(device?.gateway ?? "—")").monospacedDigit()
                }.font(.system(size: 12.5)).foregroundStyle(Color(0xC1DDD9)).lineLimit(1)
            }
            Spacer(minLength: 0)
        }.frame(height: 52)
    }
}

private enum Panel: Identifiable {
    case devices, rule(RouteRule?), check(String), details
    var id: String {
        switch self {
        case .devices: return "devices"
        case .rule(let r): return r?.id.uuidString ?? "new"
        case .check: return "check"
        case .details: return "details"
        }
    }
}

struct DashboardView: View {
    @ObservedObject var service: RoutingService
    @State private var panel: Panel?
    @State private var search = ""
    @State private var deleting: RouteRule?
    @State private var stopping = false
    private var p: Profile { service.profile }
    private var notice: Bool { service.issue != nil || service.access.warning != nil }
    private var rows: [RouteRule] {
        p.rules.filter { search.isEmpty || $0.target.localizedCaseInsensitiveContains(search) || $0.note.localizedCaseInsensitiveContains(search) }
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath.fill")
                    .font(.system(size: 17,weight:.bold)).foregroundStyle(Color.sea)
                Text("双路").font(.system(size: 18, weight: .bold))
                Spacer()
                if let time = service.report.time {
                    Text("更新于 \(time.formatted(.dateTime.hour().minute().second()))")
                        .font(.system(size: 12)).monospacedDigit().foregroundStyle(Color.info)
                }
                Button { service.refresh(forceDNS: true) } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 25,height: 25)
                }.buttonStyle(.plain).help("刷新状态  ⌘R").disabled(service.reading || !service.busy.isEmpty)
            }.padding(.leading, 67).frame(height: 42)
            HStack(spacing: 12) {
                Text("网络分流").font(.system(size: 27,weight: .bold))
                let ready = service.active && !notice
                HStack(spacing: 6) {
                    Circle().fill(notice ? Color(0xD48830) : ready ? .sea : Color(0x85999A)).frame(width: 7,height: 7)
                    Text(service.active ? (notice ? "需检查" : "已启用") : "未启用")
                }.font(.system(size: 12,weight: .medium)).foregroundStyle(ready ? Color.sea : .info)
                Spacer()
                Button { panel = .devices } label: { Label("网卡与代理", systemImage:"slider.horizontal.3") }
                    .buttonStyle(ActionStyle()).disabled(!service.editable)
                Button {
                    if service.active { stopping = true } else { service.plan() }
                } label: {
                    if !service.busy.isEmpty {
                        HStack { ProgressView().controlSize(.small); Text(service.busy) }
                    } else {
                        Label(service.active ? "停止并恢复" : "预览并启用", systemImage:service.active ? "stop.circle" : "power")
                    }
                }.buttonStyle(ActionStyle(primary: true)).disabled(!service.busy.isEmpty || service.locked || (!service.active && (p.enabled.isEmpty || service.report.time == nil || service.issue != nil)))
                    .help(service.active ? "还原本次更改" : service.issue ?? (p.enabled.isEmpty ? "请先选择规则" : "先预览更改，确认后才会启用"))
            }.padding(.top, 10).padding(.bottom, 18)
            NetworkMap(service: service)
            HStack(spacing: 8) {
                Image(systemName: notice ? "exclamationmark.triangle.fill" : "info.circle")
                Text(note).lineLimit(1).truncationMode(.tail).help(note)
                Spacer(minLength: 8)
                Button("网络详情与检测") { panel = .details }.buttonStyle(.plain).foregroundStyle(Color.sea).fontWeight(.medium)
            }.font(.system(size: 13)).foregroundStyle(notice ? Color.sand : Color.info)
                .frame(height: 42).padding(.horizontal, 4)
            table
            HStack(spacing: 7) {
                Image(systemName: "scope")
                Text(service.active ? "每 20 秒检查出口。停止后可编辑规则。" : "每个网段抽查一个地址，点击当前出口可查看路径。")
                Spacer()
                Button { panel = .check("") } label: { Label("查询地址出口", systemImage: "magnifyingglass") }
                    .buttonStyle(.plain).foregroundStyle(Color.sea).fontWeight(.semibold).keyboardShortcut("l")
            }.font(.system(size: 12.5)).foregroundStyle(Color.info).frame(height: 50).padding(.horizontal, 3)
        }.padding(.horizontal, 28).frame(minWidth: 890, minHeight: 678)
        .foregroundStyle(Color.ink).background(Color.fog.ignoresSafeArea()).tint(.sea)
        .sheet(item: $panel) { sheet in
            switch sheet {
            case .rule(let rule):
                RuleEditor(rule: rule, existing: p.rules) { values in
                    service.edit { current in
                        if let rule, let index = current.rules.firstIndex(where: { $0.id == rule.id }), let value = values.first { current.rules[index] = value }
                        else { current.rules.append(contentsOf: values); search = "" }
                    }
                }
            case .devices: DeviceEditor(profile: p, network: service.network) { new in service.edit { $0 = new } }
            case .check(let s): QueryView(initial: s, service: service)
            case .details: DetailView(service: service)
            }
        }
        .sheet(isPresented: Binding(get: { service.preview != nil }, set: { if !$0 { service.preview = nil } })) {
            if let plan = service.preview {
                PreviewView(plan: plan, proxy: service.report.proxy) { service.apply(plan) }
            }
        }
        .alert("删除这条规则？", isPresented: Binding(get:{deleting != nil},set:{if !$0 { deleting = nil }}),presenting: deleting) { rule in
            Button("删除",role:.destructive) { service.edit { $0.rules.removeAll { $0.id == rule.id } } }
            Button("取消",role:.cancel) {}
        } message: { rule in Text(rule.target) }
        .alert("停止分流并恢复网络设置？",isPresented:$stopping) {
            Button("停止并恢复") { service.stop() }
            Button("取消",role:.cancel) {}
        } message: { Text("仅移除双路添加的路由，恢复本次修改的网络设置。规则列表会保留。") }
        .alert("双路",isPresented: Binding(get:{service.error != nil},set:{if !$0 { service.error = nil }})) {
            Button("知道了",role:.cancel) {}
        } message: { Text(service.error ?? "") }
    }

    var note: String {
        if let issue = service.issue { return issue }
        if service.report.time == nil { return "正在读取本机网卡与路由…" }
        if p.enabled.isEmpty { return "请选中至少一条内网规则，或点击「添加规则」。" }
        let n = service.network
        let sample = n.internetInterface ?? "未知"
        let base = "默认网卡  \(n.defaultInterface ?? "未知")    ·    公网样本  \(sample)"
        if let warning = service.access.warning { return warning }
        if sample.hasPrefix("utun") {
            return base + "    ·    公网样本经过隧道，无法仅凭接口名判断所属应用。"
        }
        if let hint = service.access.hint { return base + "    ·    " + hint }
        return base + (service.active ? "    ·    选中的内网规则走有线网卡。" : "    ·    当前仅查看系统路由。")
    }

    var table: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("内网规则").font(.system(size: 18,weight: .semibold))
                Text(service.active ? "使用 \(p.enabled.count) / \(p.rules.count)" : "已选 \(p.enabled.count) / \(p.rules.count)").font(.system(size: 12.5)).foregroundStyle(Color.info)
                Spacer()
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Color.info)
                    TextField("搜索地址或备注", text:$search).textFieldStyle(.plain)
                    if !search.isEmpty {
                        Button { search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain)
                    }
                }.padding(.horizontal, 10).frame(width: 186,height: 32).background(Color.fog,in:RoundedRectangle(cornerRadius: 9))
                Button { panel = .rule(nil) } label: { Label("添加规则",systemImage:"plus") }
                    .buttonStyle(ActionStyle(compact:true)).keyboardShortcut("n").disabled(!service.editable)
            }.padding(.horizontal, 21).frame(height: 63)
            HStack(spacing: 0) {
                Text("选用").frame(width: 66,alignment:.leading)
                Text("目标地址").frame(maxWidth:.infinity,alignment:.leading)
                Text("类型").frame(width: 83,alignment:.leading)
                Text("当前出口").frame(width: 156,alignment:.leading)
                Text("目标出口").frame(width: 140,alignment:.leading)
                Text("操作").frame(width: 70)
            }.font(.system(size: 12,weight: .medium)).foregroundStyle(Color.info)
                .padding(.horizontal, 22).frame(height: 32).background(Color(0xF5F8F8))
            if rows.isEmpty {
                ContentUnavailableView(search.isEmpty ? "添加要走网线的地址" : "没有匹配的地址", systemImage:"point.3.connected.trianglepath.dotted",
                    description:Text(search.isEmpty ? "支持批量粘贴网段、IP 或完整域名。" : "试试其他地址或备注。"))
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        let filtered = rows
                        ForEach(filtered) { r in
                            ruleRow(r)
                            if r.id != filtered.last?.id { Divider().opacity(0.6).padding(.horizontal, 20) }
                        }
                    }
                }.frame(maxHeight:.infinity)
            }
        }.background(.white,in:RoundedRectangle(cornerRadius:16))
            .overlay(RoundedRectangle(cornerRadius:16).strokeBorder(Color.ink.opacity(0.09)))
            .clipShape(RoundedRectangle(cornerRadius: 16))
    }
    func ruleRow(_ r: RouteRule) -> some View {
        let route = service.report.routes[r.target]
        let probe = service.settings.session?.samples[r.target] ?? r.block?.probe ?? r.target
        let vpn = route?.hasPrefix("utun") == true
        let value = route == p.lan ? "有线" : route == p.wifi ? "Wi‑Fi" : vpn ? "隧道" : ""
        return HStack(spacing:0) {
            Button {
                service.edit { profile in
                    if let i = profile.rules.firstIndex(where: {$0.id == r.id}) { profile.rules[i].enabled.toggle() }
                }
            } label: {
                Image(systemName:r.enabled ? "checkmark.square.fill" : "square")
                    .font(.system(size:19,weight:.medium))
                    .foregroundStyle(r.enabled ? Color.sea : .info)
                    .frame(width:29,height:32).contentShape(Rectangle())
            }.buttonStyle(.plain).frame(width:66,alignment:.leading)
                .disabled(!service.editable).accessibilityLabel("选用 \(r.target)").accessibilityValue(r.enabled ? "已选" : "未选")
                .help(service.active ? "停止分流后可编辑" : "选择启用时生效的规则")
            VStack(alignment:.leading,spacing: 2) {
                Text(r.target).font(.system(size:14,weight:.medium,design:.monospaced)).lineLimit(1).truncationMode(.middle)
                if !r.note.isEmpty { Text(r.note).font(.system(size:11)).lineLimit(1).foregroundStyle(Color.info) }
            }.frame(maxWidth:.infinity,alignment:.leading).help(r.note.isEmpty ? r.target : r.note)
            Text(r.kind).foregroundStyle(Color.info).frame(width:83,alignment:.leading)
            Button { panel = .check(probe) } label: {
                HStack(spacing:7) {
                    Image(systemName: vpn ? "shield" : route == p.lan ? "cable.connector.horizontal" : route == p.wifi ? "wifi" : "scope")
                    Text(r.enabled ? route.map { value + "  " + $0 } ?? (r.block == nil ? "查询解析" : "读取中") : "未选用")
                        .lineLimit(1)
                }
            }.buttonStyle(.plain).foregroundStyle(vpn ? Color.sand : .sea)
                .frame(width:156,alignment:.leading).help(service.report.tests[r.target] ?? "查询当前路由")
            HStack(spacing:6) {
                Image(systemName:"cable.connector.horizontal")
                Text("有线  \(p.lan)")
            }.frame(width:140,alignment:.leading)
            HStack(spacing: 10) {
                Button { panel = .rule(r) } label: { Image(systemName:"pencil").frame(width:24,height:28) }.help("编辑")
                Button { deleting = r } label: { Image(systemName:"trash").frame(width:24,height:28) }.help("删除")
            }.buttonStyle(.plain).foregroundStyle(Color.info).frame(width:70).disabled(!service.editable)
        }.font(.system(size: 13)).padding(.horizontal,22).frame(height: 52)
            .opacity(r.enabled ? 1 : 0.63)
            .contextMenu {
                Button("复制目标") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(r.target, forType:.string) }
                Button("查询当前出口") { panel = .check(probe) }
            }
    }
}
