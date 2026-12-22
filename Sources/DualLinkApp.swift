import SwiftUI

@main
struct DualLinkApp: App {
    @StateObject private var service = RoutingService()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    var body: some Scene {
        Window("双路", id: "main") {
            DashboardView(service: service)
                .preferredColorScheme(.light)
                .onAppear { delegate.service = service }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in service.refresh() }
        }
        .defaultSize(width: 1000, height: 725)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) { }
            CommandGroup(after: .toolbar) {
                Button("刷新网络状态") { service.refresh(forceDNS: true) }.keyboardShortcut("r")
            }
        }
        MenuBarExtra {
            QuickStatus(service: service)
        } label: {
            let icon = (service.active && service.issue != nil) || service.access.warning != nil ? "exclamationmark.triangle.fill" :
                (service.active ? "point.topleft.down.to.point.bottomright.curvepath.fill" : "point.topleft.down.to.point.bottomright.curvepath")
            Label("双路", systemImage: icon)
        }
        .menuBarExtraStyle(.menu)
    }
}

private struct QuickStatus: View {
    @ObservedObject var service: RoutingService
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Text(service.active ? "双路 · \(service.profile.enabled.count) 条规则" : "双路 · 未启用")
        if let issue = service.issue { Text(issue) }
        Text("默认网卡  \(service.network.defaultInterface ?? "—")     公网样本  \(service.network.internetInterface ?? "—")")
        Divider()
        Text("Tgent 客户端  \(service.tgentState)")
        if service.access.checked {
            let c = service.access.clash
            Text("Clash Verge  \(c.state)    TUN  \(c.tunState)")
            if c.core { Text("所选节点  \(String(c.selection.prefix(35)))") }
            Text("系统代理  \(service.access.system)")
            Text("EasyConnect PAC  \(service.access.easyState)")
            if let warning = service.access.warning { Text(warning) }
        }
        Divider()
        Button("打开双路") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
            service.refresh()
        }
        Button("刷新网络状态") { service.refresh(forceDNS: true) }
            .disabled(service.reading || !service.busy.isEmpty)
        Divider()
        Button("退出双路") { NSApp.terminate(nil) }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var service: RoutingService?
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { sender.windows.first(where: { $0.canBecomeMain })?.makeKeyAndOrderFront(nil) }
        return true
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let service else { return .terminateNow }
        if !service.busy.isEmpty { NSSound.beep(); return .terminateCancel }
        if service.active {
            let alert = NSAlert()
            alert.messageText = "退出后，已应用的网络设置会保留"
            alert.informativeText = "退出将停止检查路由和域名。需要还原时，请先点击「停止并恢复」，或稍后重新打开双路。"
            alert.addButton(withTitle: "返回双路")
            alert.addButton(withTitle: "保留设置并退出")
            if alert.runModal() == .alertFirstButtonReturn {
                sender.windows.first(where: { $0.canBecomeMain })?.makeKeyAndOrderFront(nil)
                return .terminateCancel
            }
        }
        return .terminateNow
    }
}
