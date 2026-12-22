import SwiftUI

private enum EditorPalette {
    static let paper = Color(red: 244/255, green: 247/255, blue: 247/255)
    static let ink = Color(red: 17/255, green: 63/255, blue: 67/255)
    static let action = Color(red: 8/255, green: 125/255, blue: 114/255)
    static let secondary = Color(red: 0.32, green: 0.41, blue: 0.43)
    static let amber = Color(red: 0.61, green: 0.31, blue: 0.04)
}

private struct EditorPage<Content: View>: View {
    let title: String
    let button: String
    let ready: Bool
    var multiline = false
    let confirm: () -> Void
    @ViewBuilder let content: () -> Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(title)
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(EditorPalette.ink)
                .accessibilityAddTraits(.isHeader)
            content()
            Divider()
            HStack(spacing: 10) {
                if multiline {
                    Text("按 ⌘ ↩ 添加").font(.callout).foregroundStyle(EditorPalette.secondary)
                }
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(button) {
                    guard ready else { return }
                    confirm()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: multiline ? .command : [])
                .disabled(!ready)
            }
            .controlSize(.large)
        }
        .padding(26)
        .frame(width: 504, alignment: .leading)
        .background(EditorPalette.paper)
        .tint(EditorPalette.action)
        .environment(\.colorScheme, .light)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private extension View {
    func editorBorder(_ focused: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return self
            .background(.white, in: shape)
            .overlay(shape.strokeBorder(focused ? EditorPalette.action : EditorPalette.ink.opacity(0.17),
                                        lineWidth: focused ? 1.5 : 1))
    }

    func editorCaption(_ color: Color = EditorPalette.secondary) -> some View {
        self.font(.system(size: 12.5))
            .foregroundStyle(color)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct RuleBatch {
    var targets: [String] = []
    var duplicates = 0
    var warning: String?

    init(_ text: String, editing: RouteRule?, existing: [RouteRule]) {
        var seen = Set(existing.filter { $0.id != editing?.id }.compactMap { try? RouteRule.normalized($0.target) })
        for (offset, raw) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if editing != nil && (!targets.isEmpty || duplicates > 0) {
                warning = "每条规则只能有一个目标。请在「添加内网规则」中批量新增。"
                return
            }
            do {
                let target = try RouteRule.normalized(line)
                if seen.insert(target).inserted {
                    targets.append(target)
                } else {
                    duplicates += 1
                }
            } catch {
                let prefix = editing == nil ? "第 \(offset + 1) 行，" : ""
                warning = prefix + error.localizedDescription
                return
            }
        }
        if targets.isEmpty && duplicates > 0 { warning = "列表里已有相同的规则，请修改目标地址。" }
    }

    var ready: Bool { warning == nil && !targets.isEmpty }
    func rules(editing: RouteRule?, note: String) -> [RouteRule] {
        guard ready else { return [] }
        return targets.map {
            var rule = editing ?? RouteRule(target: $0)
            rule.target = $0
            rule.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
            return rule
        }
    }
}

struct RuleEditor: View {
    private let rule: RouteRule?
    private let existing: [RouteRule]
    private let save: ([RouteRule]) -> Void
    @State private var target: String
    @State private var note: String
    private enum Field { case target, note }
    @FocusState private var focus: Field?

    init(rule: RouteRule?, existing: [RouteRule], save: @escaping ([RouteRule]) -> Void) {
        self.rule = rule
        self.existing = existing
        self.save = save
        _target = State(initialValue: rule?.target ?? "")
        _note = State(initialValue: rule?.note ?? "")
    }

    var body: some View {
        let input = RuleBatch(target, editing: rule, existing: existing)
        let addLabel = input.ready && input.targets.count > 1 ? "添加 \(input.targets.count) 条规则" : "添加规则"
        EditorPage(title: rule == nil ? "添加内网规则" : "编辑内网规则",
                   button: rule == nil ? addLabel : "保存修改", ready: input.ready, multiline: rule == nil,
                   confirm: { save(input.rules(editing: rule, note: note)) }) {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text("网段、IPv4 地址或完整域名").fontWeight(.medium)
                    Spacer()
                    if rule == nil { Text("每行一条").editorCaption() }
                }
                addressField
                VStack(alignment: .leading, spacing: 0) {
                    if let warning = input.warning {
                        Label(warning, systemImage: "exclamationmark.circle")
                            .editorCaption(EditorPalette.amber)
                    } else if input.duplicates > 0 {
                        Text("将跳过 \(input.duplicates) 条重复规则。").editorCaption(EditorPalette.action)
                    } else {
                        Text("域名不支持通配符。分流只匹配系统 DNS 返回的 IPv4 地址（A 记录），共用该 IP 的其他域名也会走网线。")
                            .editorCaption()
                    }
                }
                .frame(minHeight: 39, alignment: .topLeading)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(input.targets.count > 1 ? "统一备注（选填）" : "备注（选填）").fontWeight(.medium)
                TextField("例如，研发环境", text: $note)
                    .textFieldStyle(.plain)
                    .focused($focus, equals: .note)
                    .padding(.horizontal, 12)
                    .frame(height: 37)
                    .editorBorder(focus == .note)
                    .accessibilityLabel("规则备注")
            }
        }
        .onAppear { focus = .target }
    }

    @ViewBuilder private var addressField: some View {
        Group {
            if rule == nil {
                TextEditor(text: $target)
                    .scrollContentBackground(.hidden)
                    .focused($focus, equals: .target)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 10)
                    .frame(height: 106)
                    .overlay(alignment: .topLeading) {
                        if target.isEmpty {
                            Text("10.20.0.0/16\n10.40.2.8\nportal.example.com")
                                .lineSpacing(3)
                                .foregroundStyle(EditorPalette.secondary.opacity(0.75))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
            } else {
                TextField("10.20.0.0/16", text: $target)
                    .textFieldStyle(.plain)
                    .focused($focus, equals: .target)
                    .padding(.horizontal, 12)
                    .frame(height: 37)
            }
        }
        .accessibilityLabel("内网目标地址")
        .autocorrectionDisabled()
        .font(.system(size: 14, design: .monospaced))
        .editorBorder(focus == .target)
    }
}

struct DeviceEditor: View {
    private let network: NetworkSnapshot
    private let save: (Profile) -> Void
    @State private var profile: Profile

    init(profile: Profile, network: NetworkSnapshot, save: @escaping (Profile) -> Void) {
        self.network = network
        self.save = save
        _profile = State(initialValue: profile)
    }

    var body: some View {
        let valid = profile.wifi != profile.lan &&
            network.wifiInterfaces.contains { $0.name == profile.wifi } &&
            network.ethernetInterfaces.contains { $0.name == profile.lan }
        EditorPage(title: "网卡与代理", button: "保存设置", ready: valid, confirm: { save(profile) }) {
            VStack(alignment: .leading, spacing: 16) {
                interface("外网", icon: "wifi", selection: $profile.wifi, choices: network.wifiInterfaces)
                interface("内网", icon: "cable.connector", selection: $profile.lan, choices: network.ethernetInterfaces)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Toggle("将内网规则加入 Wi-Fi 代理例外", isOn: $profile.proxyExceptions)
                    .toggleStyle(.switch)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fontWeight(.medium)
                Text("启用分流时保留原有例外，停止时还原。使用独立代理的应用可能忽略此设置。")
                    .editorCaption()
            }
            Label("VPN 仍按自身策略处理流量。这里的选择不会修改 VPN 配置。", systemImage: "lock.shield")
                .editorCaption(EditorPalette.ink)
        }
    }

    private func interface(_ title: String, icon: String, selection: Binding<String>,
                           choices: [NetworkInterfaceInfo]) -> some View {
        let current = choices.first { $0.name == selection.wrappedValue }
        return HStack(alignment: .top, spacing: 14) {
            Label(title, systemImage: icon)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(EditorPalette.ink)
                .frame(width: 76, height: 31, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                Picker(title, selection: selection) {
                    if current == nil {
                        Text(choices.isEmpty ? "未发现可用网卡" : "请选择网卡")
                            .tag(selection.wrappedValue)
                    }
                    ForEach(choices) { item in
                        Text("\(item.title)  (\(item.name))\(item.isUp ? "" : "  ·  未连接")")
                            .tag(item.name)
                    }
                }
                .labelsHidden()
                .controlSize(.large)
                .disabled(choices.isEmpty)
                .frame(maxWidth: .infinity)
                if let current, current.isUp, let ip = current.address {
                    Text("\(ip)     网关 \(current.gateway ?? "未配置")").monospacedDigit().editorCaption()
                } else if current == nil {
                    Text("请连接网卡并刷新主界面。").editorCaption(EditorPalette.amber)
                } else {
                    Text("分流前请确认此网卡已获得 IPv4 地址。").editorCaption(EditorPalette.amber)
                }
            }
        }
    }
}
