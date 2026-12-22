import AppKit
import Combine
import Foundation
import SystemConfiguration

@MainActor
final class RoutingService: ObservableObject {
    @Published private(set) var settings = Settings()
    @Published var report = Inspection()
    @Published var error: String?
    @Published var busy = ""
    @Published var preview: Preview?
    @Published var reading = false
    @Published var tgent = false
    @Published var locked = false
    @Published private(set) var lastProxyChange: String?
    private var proxyStore: SCDynamicStore?
    private var proxyChanges: AnyCancellable?
    private var timer: Timer?
    private var reload = false
    private var lastDNS = Date.distantPast
    private var generation = 0

    var access: ProxyStatus { report.access }
    var tgentState: String { report.time == nil ? "—" : (tgent ? "运行中" : "未检测到") }
    var profile: Profile { settings.draft }
    var active: Bool { settings.session != nil }
    var editable: Bool { !active && busy.isEmpty && !locked }
    var network: NetworkSnapshot { report.network }
    var issue: String? {
        if locked { return "配置无法读取，请先检查本机设置文件。" }
        if report.drift { return "域名解析结果已变化或失效，请停止后重新启用。" }
        if let warning = report.warnings.first { return warning }
        if report.time != nil {
            let wifi = network.device(profile.wifi)?.isUp == true
            let cable = network.device(profile.lan)?.isUp == true
            if !wifi && !cable { return "请连接 Wi‑Fi 热点和公司网线，并在「网卡与代理」中核对网卡。" }
            if !wifi { return "网线已连接。请连接手机热点，再按 ⌘R 刷新。" }
            if !cable { return "Wi‑Fi 已连接。请接入公司网线，再按 ⌘R 刷新。" }
        }
        return nil
    }
    let url: URL
    init(start: Bool = true) {
        url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DualLink/settings.json")
        guard start else { return }
        if FileManager.default.fileExists(atPath: url.path) {
            do { settings = try JSONDecoder().decode(Settings.self, from: Data(contentsOf: url)) }
            catch {
                locked = true
                self.error = "保留了无法读取的设置。请检查 \(url.path) 或还原备份后再启动。"
            }
        }
        observeProxyChanges()
        refresh(forceDNS: true)
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer?.tolerance = 3
    }
    private func observeProxyChanges() {
        guard let store = SCDynamicStoreCreate(nil, "DualLinkProxy" as CFString, { _,_,_ in
            NotificationCenter.default.post(name: .init("DualLinkProxyChanged"), object: nil)
        }, nil) else { return }
        let keys = [SCDynamicStoreKeyCreateProxies(nil)] as CFArray
        guard SCDynamicStoreSetNotificationKeys(store, keys, nil), SCDynamicStoreSetDispatchQueue(store, .main) else { return }
        proxyStore = store
        proxyChanges = NotificationCenter.default.publisher(for: .init("DualLinkProxyChanged"))
            .debounce(for: .milliseconds(400), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
    }
    func adopt(_ r: Inspection) {
        let n = r.network
        if profile.wifi.isEmpty { settings.draft.wifi = (n.wifiInterfaces.first(where: \.isUp) ?? n.wifiInterfaces.first)?.name ?? "" }
        if profile.lan.isEmpty { settings.draft.lan = (n.ethernetInterfaces.first(where: \.isUp) ?? n.ethernetInterfaces.first)?.name ?? "" }
        if report.access.systemKnown, r.access.systemKnown, report.access.system != r.access.system {
            let clock = Date().formatted(.dateTime.hour().minute().second())
            lastProxyChange = "\(clock)   \(report.access.system) → \(r.access.system)"
        }
        report = r
        tgent = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.dbappsecurity.sdpTgent").isEmpty
    }
    func refresh(forceDNS: Bool = false) {
        guard busy.isEmpty else { return }
        if reading { reload = true; return }
        reading = true
        let current = settings
        let id = generation
        let dns = forceDNS || Date().timeIntervalSince(lastDNS) >= 120
        Task {
            var result = await Task.detached(priority: .utility) { Inspection.read(current, dns: dns) }.value
            if id == generation && busy.isEmpty {
                if dns { self.lastDNS = Date() } else { result.drift = self.report.drift }
                self.adopt(result)
            }
            self.reading = false
            if self.reload { self.reload = false; self.refresh(forceDNS: true) }
        }
    }
    private func write(_ s: Settings) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let json = JSONEncoder()
        json.outputFormatting = [.prettyPrinted,.sortedKeys]
        try json.encode(s).write(to: url, options: .atomic)
        settings = s
        generation += 1
    }
    func edit(_ modify: (inout Profile) -> Void) {
        guard editable else { return }
        var s = settings
        modify(&s.draft)
        do { try write(s); refresh() }
        catch { self.error = "未能保存。\(error.localizedDescription)" }
    }
    func plan() {
        guard editable else { return }
        busy = "核对网关和规则…"
        let p = profile
        Task {
            do { preview = try await Task.detached { try Planner.prepare(p) }.value }
            catch { self.error = error.localizedDescription }
            busy = ""
            refresh()
        }
    }
    func apply(_ plan: Preview) {
        guard editable, profile == plan.session.profile else { return }
        preview = nil
        busy = "正在应用并检查出口…"
        generation += 1
        let s = plan.session
        Task {
            defer { busy = ""; refresh(forceDNS: true) }
            do {
                let fresh = try await Task.detached { try Planner.prepare(s.profile) }.value
                guard fresh.session == s else { throw Problem("网关、路由或解析结果已变化，请重新预览。") }
                var pending = settings
                pending.session = s
                pending.session?.pending = true
                try write(pending)
                do {
                    _ = try await Task.detached { try Admin.run(s, restoring: false) }.value
                    var complete = settings
                    complete.session = s
                    try write(complete)
                } catch {
                    let cause = error.localizedDescription
                    do {
                        let notes = try await restore(s)
                        self.error = cause + "\n" + (notes.isEmpty ? "已检查并撤销本次改动。" : notes.joined(separator: "\n"))
                    } catch {
                        self.error = cause + "\n恢复未完成，请点击「停止并恢复」重试。\n" + error.localizedDescription
                    }
                }
            } catch { self.error = error.localizedDescription }
        }
    }
    private func restore(_ s: Session) async throws -> [String] {
        let notes = try await Task.detached { try Admin.run(s, restoring: true) }.value
        if !notes.isEmpty {
            let record = url.deletingLastPathComponent().appendingPathComponent("last-recovery.json")
            try JSONEncoder().encode(s).write(to: record, options: .atomic)
        }
        var cleared = settings
        cleared.session = nil
        try write(cleared)
        report.warnings = []
        report.drift = false
        return notes
    }
    func stop() {
        guard let s = settings.session, busy.isEmpty else { return }
        busy = "正在恢复网络设置…"
        generation += 1
        Task {
            defer { busy = ""; refresh(forceDNS: true) }
            do {
                let notes = try await restore(s)
                if !notes.isEmpty { self.error = notes.joined(separator: "\n") }
            }
            catch { self.error = "恢复未完成，记录已保留，可再次尝试。\n" + error.localizedDescription }
        }
    }
}
