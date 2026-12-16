// ============================================================================
// AppMain.swift —— SmartRoute Lite 菜单栏应用（傻瓜式）
//
//  · 启动时自动安装并拉起用户级 LaunchAgent 守护进程（无需管理员密码）
//  · 守护进程监听 127.0.0.1:51901（PAC/API），内建分流代理 127.0.0.1:51902
//  · 内网走网线（出站绑定网卡）、外网走 Wi-Fi（DIRECT），全程不改路由表
// ============================================================================

import AppKit
import Darwin

let kDaemonPort = 51901
let kBaseURL = "http://127.0.0.1:\(kDaemonPort)"
let kAgentLabel = "com.smartroute.lite.agent"
let kAgentPlistPath = NSHomeDirectory() + "/Library/LaunchAgents/\(kAgentLabel).plist"
let kSupportDir = NSHomeDirectory() + "/Library/Application Support/SmartRouteLite"
let kAgentBinPath = kSupportDir + "/bin/smartroute-lite-daemon"
let kTokenSystemPath = "/Library/Application Support/SmartRouteLite/authtoken"
let kTokenUserPath = kSupportDir + "/authtoken"

// MARK: - 服务端状态模型

struct StatusInfo: Codable {
    var daemonVersion: String?
    var isEnabled: Bool?
    var proxyApplied: Bool?
    var pacUrl: String?
    var configDir: String?
    var proxyType: String?
    var proxyHost: String?
    var proxyPort: Int?
    var nicName: String?
    var wifiFirst: Bool?
    var splitProxyPort: Int?
    var interfaces: [[String: String]]?
    var cidrEnabled: Int?
    var domainEnabled: Int?
    var autoSyncOnNetworkChange: Bool?
    var watchdog: Bool?
    var internetProxy: String?
    var lastVerify: String?
    var lastApply: String?
}

// MARK: - 工具函数

func shellQuote(_ s: String) -> String {
    return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

func applescriptQuote(_ s: String) -> String {
    let escaped = s.replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
    return "\"" + escaped + "\""
}

func readToken() -> String {
    for p in [kTokenSystemPath, kTokenUserPath] {
        if let s = try? String(contentsOfFile: p, encoding: .utf8) {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { return t }
        }
    }
    return ""
}

func apiGet(_ path: String, timeout: TimeInterval = 3,
            done: @escaping (_ status: Int, _ data: Data?) -> Void) {
    guard let url = URL(string: kBaseURL + path) else { done(0, nil); return }
    var req = URLRequest(url: url)
    req.httpMethod = "GET"
    req.timeoutInterval = timeout
    URLSession.shared.dataTask(with: req) { data, resp, _ in
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        DispatchQueue.main.async { done(code, data) }
    }.resume()
}

func apiPost(_ path: String, json: Data?, token: String, timeout: TimeInterval = 6,
             done: @escaping (_ status: Int, _ data: Data?) -> Void) {
    guard let url = URL(string: kBaseURL + path) else { done(0, nil); return }
    var req = URLRequest(url: url)
    req.httpMethod = "POST"
    req.timeoutInterval = timeout
    req.httpBody = json
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    if !token.isEmpty { req.setValue(token, forHTTPHeaderField: "X-Auth-Token") }
    URLSession.shared.dataTask(with: req) { data, resp, _ in
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        DispatchQueue.main.async { done(code, data) }
    }.resume()
}

func errorText(_ data: Data?) -> String {
    guard let data = data,
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let msg = obj["error"] as? String else { return "未知错误" }
    return msg
}

func makeButton(_ title: String, _ action: Selector, _ target: AnyObject) -> NSButton {
    let b = NSButton(title: title, target: target, action: action)
    b.bezelStyle = .rounded
    b.controlSize = .regular
    return b
}

func runShell(_ cmd: String) -> (code: Int32, out: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/bash")
    p.arguments = ["-c", cmd]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    do { try p.run() } catch { return (-1, "\(error.localizedDescription)") }
    p.waitUntilExit()
    let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    return (p.terminationStatus, out)
}

func daemonReachableNow() -> Bool {
    let sem = DispatchSemaphore(value: 0)
    var okFlag = false
    guard let url = URL(string: kBaseURL + "/api/status") else { return false }
    var req = URLRequest(url: url)
    req.timeoutInterval = 1.5
    URLSession.shared.dataTask(with: req) { _, resp, _ in
        okFlag = (resp as? HTTPURLResponse)?.statusCode == 200
        sem.signal()
    }.resume()
    _ = sem.wait(timeout: .now() + 2.5)
    return okFlag
}

// MARK: - 表格行视图模型

struct RuleRowVM {
    var kind: String
    var value: String
    var note: String
    var enabled: Bool
    var isCidr: Bool
    var index: Int
}

// MARK: - AppDelegate

class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate,
                   NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {

    var statusItem: NSStatusItem!
    var window: NSWindow!
    var logWindow: NSWindow?
    var pollTimer: Timer?

    // 状态
    var daemonOK = false
    var currentCfg: SRLConfig = SRLConfig.default()
    var rows: [RuleRowVM] = []
    var nicItems: [(title: String, name: String)] = []

    // UI
    var statusLabel: NSTextField!
    var toggleBtn: NSButton!
    var refreshBtn: NSButton!
    var daemonLabel: NSTextField!
    var installBtn: NSButton!
    var restartBtn: NSButton!
    var uninstallBtn: NSButton!
    var modePopup: NSPopUpButton!
    var nicPopup: NSPopUpButton!
    var proxyHostField: NSTextField!
    var proxyPortField: NSTextField!
    var colonLabel: NSTextField!
    var saveProxyBtn: NSButton!
    var pacLabel: NSTextField!
    var copyPacBtn: NSButton!
    var autoSyncCheck: NSButton!
    var wifiFirstCheck: NSButton!
    var watchdogCheck: NSButton!
    var fallbackCheck: NSButton!
    var fallbackHostField: NSTextField!
    var fallbackPortField: NSTextField!
    var tableView: NSTableView!
    var addBtn: NSButton!
    var delBtn: NSButton!
    var toggleSelBtn: NSButton!
    var importBtn: NSButton!
    var logBtn: NSButton!
    var hintLabel: NSTextField!

    var logTextView: NSTextView?

    // MARK: 生命周期

    func applicationDidFinishLaunching(_ n: Notification) {
        buildMainMenu()   // LSUIElement 应用必须有编辑菜单，Cmd+C/V/X 才能用
        buildStatusBar()
        buildWindow()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        // 傻瓜式：自动安装/拉起守护进程，不需要任何点击
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.ensureDaemon(force: false)
        }

        pollTimer = Timer.scheduledTimer(timeInterval: 3, target: self,
                                         selector: #selector(refresh), userInfo: nil,
                                         repeats: true)
        RunLoop.main.add(pollTimer!, forMode: .common)
        refresh()
    }

    /// 主菜单：只放"编辑"菜单（剪切/拷贝/粘贴/全选/撤销），
    /// target 为 nil，由 responder chain 分发到当前输入框/文本视图。
    func buildMainMenu() {
        let edit = NSMenu(title: "编辑")
        edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        let cut = edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        let copy = edit.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        let paste = edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        let selectAll = edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        for (item, tag) in [(cut, 1), (copy, 2), (paste, 3), (selectAll, 4)] {
            item.tag = tag
            item.target = nil
        }
        let editItem = NSMenuItem()
        editItem.submenu = edit
        let main = NSMenu()
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

    // MARK: 状态栏

    func buildStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let btn = statusItem.button {
            if let img = NSImage(systemSymbolName: "arrow.triangle.branch",
                                 accessibilityDescription: "SmartRoute Lite") {
                img.isTemplate = true
                btn.image = img
            } else {
                btn.title = "SR"
            }
            let menu = NSMenu()
            menu.delegate = self
            statusItem.menu = menu
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let on = currentCfg.isEnabled
        let head = NSMenuItem(title: "SmartRoute Lite — 分流\(daemonOK ? (on ? "已开启" : "未开启") : "守护进程未运行")",
                              action: nil, keyEquivalent: "")
        head.isEnabled = false
        menu.addItem(head)
        menu.addItem(.separator())

        let t = NSMenuItem(title: on ? "关闭分流" : "开启分流",
                           action: #selector(toggleProxy), keyEquivalent: "t")
        t.target = self
        t.isEnabled = daemonOK
        menu.addItem(t)

        let w = NSMenuItem(title: "打开控制窗口", action: #selector(showWindow), keyEquivalent: "o")
        w.target = self
        menu.addItem(w)
        menu.addItem(.separator())

        let i = NSMenuItem(title: "重置守护进程", action: #selector(installDaemon), keyEquivalent: "")
        i.target = self
        menu.addItem(i)
        let r = NSMenuItem(title: "重启守护进程", action: #selector(restartDaemon), keyEquivalent: "")
        r.target = self
        r.isEnabled = daemonOK
        menu.addItem(r)
        let u = NSMenuItem(title: "卸载守护进程…", action: #selector(uninstallDaemon), keyEquivalent: "")
        u.target = self
        menu.addItem(u)
        menu.addItem(.separator())

        let c = NSMenuItem(title: "复制 PAC 地址", action: #selector(copyPac), keyEquivalent: "")
        c.target = self
        c.isEnabled = daemonOK
        menu.addItem(c)
        let doc = NSMenuItem(title: "使用说明", action: #selector(openDocs), keyEquivalent: "")
        doc.target = self
        menu.addItem(doc)

        let q = NSMenuItem(title: "退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(q)
    }

    // MARK: 窗口构建

    func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 560),
                          styleMask: [.titled, .closable, .miniaturizable],
                          backing: .buffered, defer: false)
        // 关键：程序化创建的窗口默认 isReleasedWhenClosed=true，点关闭按钮会被
        // 过度释放，之后再从菜单打开就 SIGSEGV。必须显式关闭该行为。
        window.isReleasedWhenClosed = false
        window.title = "SmartRoute Lite 分流控制"
        window.delegate = self
        window.center()

        let content = NSView(frame: NSRect(x: 0, y: 0, width: 780, height: 560))

        // 第一行：总状态
        statusLabel = NSTextField(labelWithString: "○ 守护进程未运行")
        statusLabel.frame = NSRect(x: 20, y: 508, width: 440, height: 24)
        statusLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        content.addSubview(statusLabel)

        toggleBtn = makeButton("开启分流", #selector(toggleProxy), self)
        toggleBtn.frame = NSRect(x: 570, y: 505, width: 95, height: 30)
        content.addSubview(toggleBtn)

        refreshBtn = makeButton("刷新", #selector(refresh), self)
        refreshBtn.frame = NSRect(x: 672, y: 505, width: 88, height: 30)
        content.addSubview(refreshBtn)

        // 第二行：守护进程
        daemonLabel = NSTextField(labelWithString: "守护进程：未安装")
        daemonLabel.frame = NSRect(x: 20, y: 474, width: 420, height: 22)
        content.addSubview(daemonLabel)

        installBtn = makeButton("重置守护进程", #selector(installDaemon), self)
        installBtn.frame = NSRect(x: 448, y: 470, width: 120, height: 28)
        content.addSubview(installBtn)

        restartBtn = makeButton("重启", #selector(restartDaemon), self)
        restartBtn.frame = NSRect(x: 574, y: 470, width: 62, height: 28)
        content.addSubview(restartBtn)

        uninstallBtn = makeButton("卸载", #selector(uninstallDaemon), self)
        uninstallBtn.frame = NSRect(x: 642, y: 470, width: 62, height: 28)
        content.addSubview(uninstallBtn)

        // 第三行：分流出口
        let exitLabel = NSTextField(labelWithString: "分流出口:")
        exitLabel.frame = NSRect(x: 20, y: 443, width: 70, height: 22)
        content.addSubview(exitLabel)

        modePopup = NSPopUpButton(frame: NSRect(x: 92, y: 440, width: 150, height: 26))
        modePopup.addItems(withTitles: ["内网走网线（内建代理）", "外部 SOCKS5", "外部 HTTP"])
        modePopup.target = self
        modePopup.action = #selector(modeChanged)
        content.addSubview(modePopup)

        nicPopup = NSPopUpButton(frame: NSRect(x: 248, y: 440, width: 180, height: 26))
        nicPopup.addItems(withTitles: ["自动（有线网卡）"])
        content.addSubview(nicPopup)

        proxyHostField = NSTextField(string: "127.0.0.1")
        proxyHostField.frame = NSRect(x: 248, y: 441, width: 130, height: 24)
        proxyHostField.placeholderString = "代理主机"
        content.addSubview(proxyHostField)

        colonLabel = NSTextField(labelWithString: ":")
        colonLabel.frame = NSRect(x: 380, y: 443, width: 10, height: 22)
        content.addSubview(colonLabel)

        proxyPortField = NSTextField(string: "61002")
        proxyPortField.frame = NSRect(x: 392, y: 441, width: 62, height: 24)
        proxyPortField.placeholderString = "端口"
        content.addSubview(proxyPortField)

        let exitHint = NSTextField(labelWithString: "内网走网线，外网走 Wi-Fi")
        exitHint.frame = NSRect(x: 470, y: 444, width: 200, height: 18)
        exitHint.font = .systemFont(ofSize: 10)
        exitHint.textColor = .secondaryLabelColor
        content.addSubview(exitHint)

        saveProxyBtn = makeButton("保存出口", #selector(saveProxy), self)
        saveProxyBtn.frame = NSRect(x: 680, y: 440, width: 80, height: 28)
        content.addSubview(saveProxyBtn)

        // 第四行：PAC 地址 + 自动重应用
        pacLabel = NSTextField(labelWithString: "PAC: http://127.0.0.1:\(kDaemonPort)/proxy.pac")
        pacLabel.frame = NSRect(x: 20, y: 411, width: 430, height: 20)
        pacLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        content.addSubview(pacLabel)

        copyPacBtn = makeButton("复制", #selector(copyPac), self)
        copyPacBtn.frame = NSRect(x: 456, y: 407, width: 62, height: 26)
        content.addSubview(copyPacBtn)

        autoSyncCheck = NSButton(checkboxWithTitle: "网络变化自动重应用", target: self, action: #selector(saveProxy))
        autoSyncCheck.frame = NSRect(x: 20, y: 389, width: 180, height: 24)
        autoSyncCheck.state = .on
        content.addSubview(autoSyncCheck)

        // 第五行：Wi-Fi 优先
        wifiFirstCheck = NSButton(checkboxWithTitle: "Wi-Fi 服务优先", target: self, action: #selector(saveProxy))
        wifiFirstCheck.frame = NSRect(x: 210, y: 389, width: 150, height: 24)
        wifiFirstCheck.state = .on
        content.addSubview(wifiFirstCheck)

        watchdogCheck = NSButton(checkboxWithTitle: "自愈守护（10秒校验）", target: self, action: #selector(saveProxy))
        watchdogCheck.frame = NSRect(x: 370, y: 389, width: 200, height: 24)
        watchdogCheck.state = .on
        content.addSubview(watchdogCheck)

        // 外网兜底行：未命中规则的外网流量走 Clash 等本地代理，关闭时自动回退直连
        let fbLabel = NSTextField(labelWithString: "外网兜底:")
        fbLabel.frame = NSRect(x: 20, y: 361, width: 70, height: 22)
        content.addSubview(fbLabel)

        fallbackCheck = NSButton(checkboxWithTitle: "外网走 Clash 等代理", target: self, action: #selector(saveProxy))
        fallbackCheck.frame = NSRect(x: 92, y: 361, width: 160, height: 22)
        fallbackCheck.state = .on
        content.addSubview(fallbackCheck)

        fallbackHostField = NSTextField(string: "127.0.0.1")
        fallbackHostField.frame = NSRect(x: 258, y: 361, width: 110, height: 23)
        fallbackHostField.placeholderString = "代理主机"
        content.addSubview(fallbackHostField)

        let fbColon = NSTextField(labelWithString: ":")
        fbColon.frame = NSRect(x: 370, y: 363, width: 10, height: 20)
        content.addSubview(fbColon)

        fallbackPortField = NSTextField(string: "7897")
        fallbackPortField.frame = NSRect(x: 381, y: 361, width: 55, height: 23)
        fallbackPortField.placeholderString = "端口"
        content.addSubview(fallbackPortField)

        let fbHint = NSTextField(labelWithString: "未命中规则的外网流量经此代理出去（Clash 关闭时自动回退直连）；请在 Clash 关闭「系统代理」避免争抢")
        fbHint.frame = NSRect(x: 445, y: 362, width: 320, height: 26)
        fbHint.font = .systemFont(ofSize: 10)
        fbHint.textColor = .secondaryLabelColor
        fbHint.lineBreakMode = .byWordWrapping
        fbHint.maximumNumberOfLines = 2
        content.addSubview(fbHint)

        // 规则表
        tableView = NSTableView(frame: .zero)
        let scroll = NSScrollView(frame: NSRect(x: 20, y: 92, width: 740, height: 256))
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder

        let enabledCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("enabled"))
        enabledCol.title = "启用"
        enabledCol.width = 52
        let cell = NSButtonCell()
        cell.setButtonType(.switch)
        cell.title = ""
        enabledCol.dataCell = cell
        enabledCol.isEditable = true

        let kindCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("kind"))
        kindCol.title = "类型"
        kindCol.width = 64

        let valueCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("value"))
        valueCol.title = "规则（网段 CIDR / 域名）"
        valueCol.width = 250

        let noteCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("note"))
        noteCol.title = "备注"
        noteCol.width = 360

        tableView.addTableColumn(enabledCol)
        tableView.addTableColumn(kindCol)
        tableView.addTableColumn(valueCol)
        tableView.addTableColumn(noteCol)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = 24
        tableView.allowsMultipleSelection = true
        tableView.usesAlternatingRowBackgroundColors = true

        scroll.documentView = tableView
        content.addSubview(scroll)

        // 操作按钮行
        addBtn = makeButton("添加规则", #selector(addRule), self)
        addBtn.frame = NSRect(x: 20, y: 58, width: 95, height: 28)
        content.addSubview(addBtn)

        delBtn = makeButton("删除选中", #selector(deleteSelected), self)
        delBtn.frame = NSRect(x: 122, y: 58, width: 95, height: 28)
        content.addSubview(delBtn)

        toggleSelBtn = makeButton("启用/停用选中", #selector(toggleSelected), self)
        toggleSelBtn.frame = NSRect(x: 224, y: 58, width: 125, height: 28)
        content.addSubview(toggleSelBtn)

        importBtn = makeButton("批量导入", #selector(importRules), self)
        importBtn.frame = NSRect(x: 356, y: 58, width: 95, height: 28)
        content.addSubview(importBtn)

        logBtn = makeButton("守护进程日志", #selector(showLogWindow), self)
        logBtn.frame = NSRect(x: 458, y: 58, width: 118, height: 28)
        content.addSubview(logBtn)

        hintLabel = NSTextField(labelWithString:
            "内网命中规则 → 网线（本地分流代理绑定网卡，127.0.0.1:51902）；外网 → Wi-Fi 直连。全程不修改系统路由表。")
        hintLabel.frame = NSRect(x: 20, y: 24, width: 740, height: 30)
        hintLabel.font = .systemFont(ofSize: 10)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.lineBreakMode = .byWordWrapping
        hintLabel.maximumNumberOfLines = 2
        content.addSubview(hintLabel)

        window.contentView = content
        updateModeVisibility()
    }

    // MARK: 刷新

    @objc func refresh() {
        let token = readToken()
        apiGet("/api/status") { [weak self] code, data in
            guard let self = self else { return }
            self.daemonOK = (code == 200)
            if code == 200, let data = data,
               let info = try? JSONDecoder().decode(StatusInfo.self, from: data) {
                self.applyStatus(info)
            } else {
                self.applyNoDaemon()
            }
            if code == 200 {
                self.fetchConfig(token: token)
            } else {
                self.rows = []
                self.tableView.reloadData()
            }
            self.updateButtons()
        }
    }

    func applyStatus(_ info: StatusInfo) {
        let on = info.isEnabled ?? false
        let dot = on ? "🟢" : "🟡"
        statusLabel.stringValue = "\(dot) 守护进程 v\(info.daemonVersion ?? "?") 运行中 · 分流\(on ? "已开启" : "未开启")"
        statusLabel.textColor = on ? .systemGreen : .systemOrange
        toggleBtn.title = on ? "关闭分流" : "开启分流"
        daemonLabel.stringValue = "守护进程：LaunchAgent（\(kAgentLabel)，登录自启）· \(info.configDir ?? "")"
        if let url = info.pacUrl { pacLabel.stringValue = "PAC: \(url)" }

        // 分流出口模式
        let type = (info.proxyType ?? "nic").lowercased()
        modePopup.selectItem(at: type == "socks5" ? 1 : (type == "http" ? 2 : 0))

        // 网卡下拉
        rebuildNicItems(info.interfaces ?? [])
        if let nic = info.nicName {
            selectNic(nic)
        }

        if type != "nic" {
            if let h = info.proxyHost, let p = info.proxyPort {
                if proxyHostField.currentEditor() == nil { proxyHostField.stringValue = h }
                if proxyPortField.currentEditor() == nil { proxyPortField.stringValue = String(p) }
            }
        }
        if let sync = info.autoSyncOnNetworkChange {
            autoSyncCheck.state = sync ? .on : .off
        }
        if let wf = info.wifiFirst {
            wifiFirstCheck.state = wf ? .on : .off
        }
        if let wd = info.watchdog {
            watchdogCheck.state = wd ? .on : .off
        }
        if let fb = info.internetProxy {
            let on = !fb.trimmingCharacters(in: .whitespaces).isEmpty
            fallbackCheck.state = on ? .on : .off
            let seg = fb.split(separator: ":", maxSplits: 1)
            if seg.count == 2 {
                if fallbackHostField.currentEditor() == nil { fallbackHostField.stringValue = String(seg[0]) }
                if fallbackPortField.currentEditor() == nil { fallbackPortField.stringValue = String(seg[1]) }
            }
        }
        updateModeVisibility()
        if let last = info.lastApply, !last.isEmpty {
            hintLabel.stringValue = "最近应用结果：\(last)　|　内网命中规则 → 网线；外网 → Wi-Fi 直连。"
        }
        currentCfg.isEnabled = on
    }

    func applyNoDaemon() {
        statusLabel.stringValue = "○ 守护进程未运行（正在自动安装/拉起，无需操作）"
        statusLabel.textColor = .secondaryLabelColor
        toggleBtn.title = "开启分流"
        daemonLabel.stringValue = "守护进程：LaunchAgent（\(kAgentLabel)）· 未运行"
        hintLabel.stringValue = "内网命中规则 → 网线；外网 → Wi-Fi 直连。守护进程由应用自动安装为用户级 LaunchAgent，无需管理员密码。"
    }

    func rebuildNicItems(_ interfaces: [[String: String]]) {
        var items: [(String, String)] = [("自动（有线网卡）", "auto")]
        for ifc in interfaces {
            let name = ifc["name"] ?? ""
            guard !name.isEmpty else { continue }
            let type = ifc["type"] ?? ""
            let ip = ifc["ipv4"] ?? ""
            let title = ip.isEmpty ? "\(name)（\(type)）" : "\(name)（\(type) · \(ip)）"
            items.append((title, name))
        }
        // 仅在内容变化时重建，避免打断用户选择
        let newSig = items.map { $0.1 }.joined(separator: ",")
        let oldSig = nicItems.map { $0.1 }.joined(separator: ",")
        guard newSig != oldSig else { return }
        let selected = nicItems.indices.contains(nicPopup.indexOfSelectedItem)
            ? nicItems[nicPopup.indexOfSelectedItem].1 : "auto"
        nicItems = items
        nicPopup.removeAllItems()
        nicPopup.addItems(withTitles: items.map { $0.0 })
        selectNic(selected)
    }

    func selectNic(_ name: String) {
        if let idx = nicItems.firstIndex(where: { $0.1 == name }) {
            nicPopup.selectItem(at: idx)
        }
    }

    func updateModeVisibility() {
        let isNic = modePopup.indexOfSelectedItem == 0
        nicPopup.isHidden = !isNic
        proxyHostField.isHidden = isNic
        colonLabel.isHidden = isNic
        proxyPortField.isHidden = isNic
    }

    @objc func modeChanged() {
        updateModeVisibility()
    }

    func updateButtons() {
        toggleBtn.isEnabled = daemonOK
        restartBtn.isEnabled = daemonOK
        uninstallBtn.isEnabled = daemonOK
        saveProxyBtn.isEnabled = daemonOK
        addBtn.isEnabled = daemonOK
        delBtn.isEnabled = daemonOK && !rows.isEmpty
        toggleSelBtn.isEnabled = daemonOK && !rows.isEmpty
        importBtn.isEnabled = daemonOK
        logBtn.isEnabled = daemonOK
        copyPacBtn.isEnabled = daemonOK
        autoSyncCheck.isEnabled = daemonOK
        wifiFirstCheck.isEnabled = daemonOK
        watchdogCheck.isEnabled = daemonOK
        fallbackCheck.isEnabled = daemonOK
        fallbackHostField.isEnabled = daemonOK
        fallbackPortField.isEnabled = daemonOK
    }

    func fetchConfig(token: String) {
        apiGet("/api/config") { [weak self] code, data in
            guard let self = self else { return }
            guard code == 200, let data = data,
                  let cfg = try? JSONDecoder().decode(SRLConfig.self, from: data) else { return }
            self.currentCfg = cfg
            self.rebuildRows()
            self.tableView.reloadData()
        }
    }

    func rebuildRows() {
        var out: [RuleRowVM] = []
        for (i, r) in currentCfg.cidrRules.enumerated() {
            out.append(RuleRowVM(kind: "网段", value: r.cidr, note: r.note, enabled: r.isEnabled, isCidr: true, index: i))
        }
        for (i, r) in currentCfg.domainRules.enumerated() {
            out.append(RuleRowVM(kind: "域名", value: r.domain, note: r.note, enabled: r.isEnabled, isCidr: false, index: i))
        }
        rows = out
    }

    // MARK: 配置提交

    func postConfig(_ cfg: SRLConfig, done: ((Bool) -> Void)? = nil) {
        guard let data = try? JSONEncoder().encode(cfg) else { return }
        apiPost("/api/config", json: data, token: readToken()) { [weak self] code, resp in
            guard let self = self else { return }
            if code == 200 {
                self.currentCfg = cfg
                self.rebuildRows()
                self.tableView.reloadData()
                self.refresh()
                done?(true)
            } else if code == 401 {
                self.showError("凭据校验失败", "无法写入配置（令牌不匹配）。请「重置守护进程」后重试。")
                done?(false)
            } else {
                self.showError("保存失败", errorText(resp))
                done?(false)
            }
        }
    }

    func showError(_ title: String, _ msg: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = msg
        a.alertStyle = .warning
        a.runModal()
    }

    func showInfo(_ title: String, _ msg: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = msg
        a.alertStyle = .informational
        a.runModal()
    }

    // MARK: 守护进程生命周期（用户级 LaunchAgent，全程无密码）

    func daemonServiceLoaded() -> Bool {
        let uid = getuid()
        let (_, out) = runShell("launchctl print gui/\(uid)/\(kAgentLabel) 2>/dev/null | head -1")
        return out.contains(kAgentLabel)
    }

    func ensureDaemon(force: Bool) {
        DispatchQueue.global().async { [weak self] in
            guard let self = self else { return }
            // 运行中且二进制一致 → 什么都不做（绝不误杀健康守护进程）
            var reachable = daemonReachableNow() || { usleep(1_500_000); return daemonReachableNow() }()
            if reachable && !force {
                if let src = self.bundledDaemonPath(),
                   let s1 = try? FileManager.default.attributesOfItem(atPath: src.path)[.size] as? Int,
                   let s2 = try? FileManager.default.attributesOfItem(atPath: kAgentBinPath)[.size] as? Int,
                   s1 == s2 {
                    return  // 正常运行且版本一致
                }
            }
            self.installAgentInternal(onlyIfNeeded: reachable && !force)
            _ = reachable
        }
    }

    func bundledDaemonPath() -> URL? {
        guard let execDir = Bundle.main.executableURL?.deletingLastPathComponent() else { return nil }
        let p = execDir.appendingPathComponent("smartroute-lite-daemon")
        return FileManager.default.fileExists(atPath: p.path) ? p : nil
    }

    func installAgentInternal(onlyIfNeeded: Bool = false) {
        var resultText = ""
        var silent = false
        defer {
            DispatchQueue.main.async { [weak self] in
                self?.refresh()
                if !resultText.isEmpty && !silent { self?.showInfo("守护进程", resultText) }
            }
        }
        guard let src = bundledDaemonPath() else {
            resultText = "应用包缺少守护进程组件（\(Bundle.main.bundlePath)），请使用完整安装包。"
            return
        }
        let fm = FileManager.default
        do {
            try fm.createDirectory(atPath: kSupportDir + "/bin",
                                   withIntermediateDirectories: true, attributes: nil)
            try? fm.removeItem(atPath: kAgentBinPath)
            try fm.copyItem(atPath: src.path, toPath: kAgentBinPath)
            try fm.setAttributes([FileAttributeKey.posixPermissions: 0o755], ofItemAtPath: kAgentBinPath)
        } catch {
            resultText = "安装守护进程失败: \(error.localizedDescription)"
            return
        }

        // LaunchAgent plist（RunAtLoad 登录自启，KeepAlive 崩溃自动拉起）
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key><string>\(kAgentLabel)</string>
            <key>ProgramArguments</key>
            <array><string>\(kAgentBinPath)</string></array>
            <key>RunAtLoad</key><true/>
            <key>KeepAlive</key><true/>
            <key>ThrottleInterval</key><integer>5</integer>
            <key>StandardOutPath</key><string>\(kSupportDir)/launchd.out.log</string>
            <key>StandardErrorPath</key><string>\(kSupportDir)/launchd.err.log</string>
        </dict>
        </plist>
        """
        try? fm.createDirectory(atPath: NSHomeDirectory() + "/Library/LaunchAgents",
                                withIntermediateDirectories: true, attributes: nil)
        try? plist.write(toFile: kAgentPlistPath, atomically: true, encoding: .utf8)

        let uid = getuid()
        // 1) 若服务在跑，先等 bootout 完成（避免 SIGTERM/bootstrap 竞态）
        if daemonServiceLoaded() {
            _ = runShell("launchctl bootout gui/\(uid)/\(kAgentLabel) 2>/dev/null; true")
            for _ in 0..<10 where daemonServiceLoaded() { usleep(500_000) }
        }
        // 2) bootstrap（带重试，launchd 注销刚完成时常报 I/O error）
        var bootOk = false
        for _ in 0..<5 {
            let r1 = runShell("launchctl bootstrap gui/\(uid) \(shellQuote(kAgentPlistPath)) 2>&1")
            bootOk = r1.code == 0
            if bootOk { break }
            usleep(1_000_000)
        }
        if bootOk {
            _ = runShell("launchctl kickstart -k gui/\(uid)/\(kAgentLabel)")
        } else if daemonServiceLoaded() {
            _ = runShell("launchctl kickstart -k gui/\(uid)/\(kAgentLabel)")
        }
        // 3) 等待服务就绪
        var up = false
        for _ in 0..<24 {
            if daemonReachableNow() { up = true; break }
            usleep(500_000)
        }
        silent = up && onlyIfNeeded
        resultText = up
            ? "守护进程已就绪（用户级 LaunchAgent，登录自启、崩溃自动拉起）。\nPAC/API: 127.0.0.1:51901 · 分流代理: 127.0.0.1:51902"
            : "守护进程已安装，但尚未响应，稍后可点「重置守护进程」。"
    }

    @objc func installDaemon() {
        installBtn.isEnabled = false
        ensureDaemon(force: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            self?.installBtn.isEnabled = true
        }
    }

    @objc func restartDaemon() {
        restartBtn.isEnabled = false
        DispatchQueue.global().async { [weak self] in
            let uid = getuid()
            _ = runShell("launchctl kickstart -k gui/\(uid)/\(kAgentLabel)")
            DispatchQueue.main.async {
                self?.restartBtn.isEnabled = true
                self?.refresh()
            }
        }
    }

    @objc func uninstallDaemon() {
        let a = NSAlert()
        a.messageText = "卸载守护进程"
        a.informativeText = "将停止守护进程并恢复系统代理为直连（系统路由表本就未被改动）。配置与日志保留在 \(kSupportDir)，可随时重装。"
        a.addButton(withTitle: "卸载")
        a.addButton(withTitle: "取消")
        if a.runModal() != .alertFirstButtonReturn { return }
        uninstallBtn.isEnabled = false
        DispatchQueue.global().async { [weak self] in
            let uid = getuid()
            _ = runShell("launchctl bootout gui/\(uid)/\(kAgentLabel)")
            try? FileManager.default.removeItem(atPath: kAgentPlistPath)
            DispatchQueue.main.async {
                self?.uninstallBtn.isEnabled = true
                self?.refresh()
            }
        }
    }

    // MARK: 动作

    @objc func showWindow() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func toggleProxy() {
        let action = currentCfg.isEnabled ? "off" : "on"
        let body = try? JSONSerialization.data(withJSONObject: ["action": action])
        apiPost("/api/proxy", json: body, token: readToken()) { [weak self] code, resp in
            guard let self = self else { return }
            if code == 200 {
                self.refresh()
            } else if code == 401 {
                self.showError("凭据校验失败", "无法控制分流（令牌不匹配）。请「重置守护进程」后重试。")
            } else {
                self.showError("操作失败", errorText(resp))
            }
        }
    }

    @objc func saveProxy() {
        var cfg = currentCfg
        let idx = modePopup.indexOfSelectedItem
        cfg.proxy.type = ["nic", "socks5", "http"][max(0, min(2, idx))]
        if nicItems.indices.contains(nicPopup.indexOfSelectedItem) {
            cfg.proxy.nicName = nicItems[nicPopup.indexOfSelectedItem].1
        }
        cfg.proxy.host = proxyHostField.stringValue.trimmingCharacters(in: .whitespaces)
        let portStr = proxyPortField.stringValue.trimmingCharacters(in: .whitespaces)
        guard let port = Int(portStr), port >= 1, port <= 65535 else {
            showError("出口配置不合法", "端口应为 1-65535 的数字。")
            return
        }
        cfg.proxy.port = port
        cfg.autoSyncOnNetworkChange = autoSyncCheck.state == .on
        cfg.wifiFirst = wifiFirstCheck.state == .on
        cfg.watchdog = watchdogCheck.state == .on
        cfg.internetProxy = fallbackCheck.state == .on
            ? "\(fallbackHostField.stringValue.trimmingCharacters(in: .whitespaces)):\(fallbackPortField.stringValue.trimmingCharacters(in: .whitespaces))"
            : ""
        postConfig(cfg)
    }

    @objc func addRule() {
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 210),
                             styleMask: [.titled], backing: .buffered, defer: false)
        sheet.title = "添加规则"
        let v = NSView(frame: sheet.contentRect(forFrameRect: sheet.frame))

        let typePop = NSPopUpButton(frame: NSRect(x: 100, y: 160, width: 120, height: 26))
        typePop.addItems(withTitles: ["网段 (CIDR)", "域名"])
        let typeL = NSTextField(labelWithString: "类型:")
        typeL.frame = NSRect(x: 30, y: 163, width: 60, height: 20)
        v.addSubview(typeL); v.addSubview(typePop)

        let valF = NSTextField(string: "")
        valF.frame = NSRect(x: 100, y: 120, width: 290, height: 24)
        valF.placeholderString = "如 10.66.0.0/16 或 *.corp.example.com"
        let valL = NSTextField(labelWithString: "规则:")
        valL.frame = NSRect(x: 30, y: 123, width: 60, height: 20)
        v.addSubview(valL); v.addSubview(valF)

        let noteF = NSTextField(string: "")
        noteF.frame = NSRect(x: 100, y: 85, width: 290, height: 24)
        noteF.placeholderString = "备注（可选）"
        let noteL = NSTextField(labelWithString: "备注:")
        noteL.frame = NSRect(x: 30, y: 88, width: 60, height: 20)
        v.addSubview(noteL); v.addSubview(noteF)

        let okBtn = NSButton(title: "添加", target: self, action: #selector(sheetAddOK(_:)))
        okBtn.bezelStyle = .rounded
        okBtn.frame = NSRect(x: 190, y: 30, width: 90, height: 30)
        let cancelBtn = NSButton(title: "取消", target: self, action: #selector(sheetClose(_:)))
        cancelBtn.bezelStyle = .rounded
        cancelBtn.frame = NSRect(x: 295, y: 30, width: 90, height: 30)
        v.addSubview(okBtn); v.addSubview(cancelBtn)
        sheet.contentView = v
        sheet.center()

        objc_setAssociatedObject(sheet, "typePop", typePop, .OBJC_ASSOCIATION_RETAIN)
        objc_setAssociatedObject(sheet, "valF", valF, .OBJC_ASSOCIATION_RETAIN)
        objc_setAssociatedObject(sheet, "noteF", noteF, .OBJC_ASSOCIATION_RETAIN)

        window.beginSheet(sheet) { _ in }
    }

    @objc func sheetAddOK(_ sender: NSButton) {
        guard let sheet = sender.window else { return }
        let typePop = objc_getAssociatedObject(sheet, "typePop") as? NSPopUpButton
        let valF = objc_getAssociatedObject(sheet, "valF") as? NSTextField
        let noteF = objc_getAssociatedObject(sheet, "noteF") as? NSTextField
        let isCidr = (typePop?.indexOfSelectedItem ?? 0) == 0
        let value = (valF?.stringValue ?? "").trimmingCharacters(in: .whitespaces)
        let note = noteF?.stringValue ?? ""
        var cfg = currentCfg
        if isCidr {
            guard isValidCidrRule(value) else {
                showError("规则不合法", "网段格式应为 a.b.c.d/前缀，如 10.66.0.0/16（不允许 0.0.0.0/0）")
                return
            }
            if cfg.cidrRules.contains(where: { $0.cidr == value }) {
                showError("规则重复", "\(value) 已存在")
                return
            }
            cfg.cidrRules.append(CidrRule(cidr: value, note: note, isEnabled: true))
        } else {
            guard isValidDomainRule(value) else {
                showError("规则不合法", "域名格式如 corp.example.com，支持 *.example.com 通配")
                return
            }
            if cfg.domainRules.contains(where: { $0.domain == value }) {
                showError("规则重复", "\(value) 已存在")
                return
            }
            cfg.domainRules.append(DomainRule(domain: value, note: note, isEnabled: true))
        }
        sheet.sheetParent?.endSheet(sheet)
        postConfig(cfg)
    }

    @objc func sheetClose(_ sender: NSButton) {
        guard let sheet = sender.window else { return }
        sheet.sheetParent?.endSheet(sheet)
    }

    @objc func deleteSelected() {
        let sel = tableView.selectedRowIndexes
        guard !sel.isEmpty else { return }
        var cfg = currentCfg
        var cidrDel: [Int] = []
        var domainDel: [Int] = []
        for r in rows.enumerated() where sel.contains(r.offset) {
            if r.element.isCidr { cidrDel.append(r.element.index) } else { domainDel.append(r.element.index) }
        }
        for i in cidrDel.sorted(by: >) { cfg.cidrRules.remove(at: i) }
        for i in domainDel.sorted(by: >) { cfg.domainRules.remove(at: i) }
        postConfig(cfg)
    }

    @objc func toggleSelected() {
        let sel = tableView.selectedRowIndexes
        guard !sel.isEmpty else { return }
        var cfg = currentCfg
        let targets = rows.enumerated().filter { sel.contains($0.offset) }
        let allEnabled = targets.allSatisfy { $0.element.enabled }
        for t in targets {
            if t.element.isCidr { cfg.cidrRules[t.element.index].isEnabled = !allEnabled }
            else { cfg.domainRules[t.element.index].isEnabled = !allEnabled }
        }
        postConfig(cfg)
    }

    @objc func importRules() {
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 340),
                             styleMask: [.titled], backing: .buffered, defer: false)
        sheet.title = "批量导入规则"
        let v = NSView(frame: sheet.contentRect(forFrameRect: sheet.frame))

        let tip = NSTextField(wrappingLabelWithString:
            "每行一条，# 开头为注释。网段示例：10.66.0.0/16；域名示例：corp.example.com 或 *.example.com。重复与非法行将自动跳过。")
        tip.frame = NSRect(x: 20, y: 280, width: 460, height: 44)
        tip.font = .systemFont(ofSize: 11)
        v.addSubview(tip)

        let scroll = NSScrollView(frame: NSRect(x: 20, y: 70, width: 460, height: 200))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let tv = NSTextView(frame: scroll.bounds)
        tv.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        tv.autoresizingMask = [.width]
        tv.string = "# 粘贴规则，每行一条\n10.66.0.0/16\n*.corp.example.com\n"
        scroll.documentView = tv
        v.addSubview(scroll)

        let okBtn = NSButton(title: "导入", target: self, action: #selector(importOK(_:)))
        okBtn.bezelStyle = .rounded
        okBtn.frame = NSRect(x: 270, y: 24, width: 90, height: 30)
        let cancelBtn = NSButton(title: "取消", target: self, action: #selector(sheetClose(_:)))
        cancelBtn.bezelStyle = .rounded
        cancelBtn.frame = NSRect(x: 380, y: 24, width: 90, height: 30)
        v.addSubview(okBtn); v.addSubview(cancelBtn)
        sheet.contentView = v
        sheet.center()
        objc_setAssociatedObject(sheet, "importTV", tv, .OBJC_ASSOCIATION_RETAIN)
        window.beginSheet(sheet) { _ in }
    }

    @objc func importOK(_ sender: NSButton) {
        guard let sheet = sender.window,
              let tv = objc_getAssociatedObject(sheet, "importTV") as? NSTextView else { return }
        var cfg = currentCfg
        var added = 0, skipped = 0
        for raw in tv.string.split(separator: "\n") {
            var line = String(raw).trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if let hashIdx = line.firstIndex(of: "#") {
                line = String(line[line.startIndex..<hashIdx]).trimmingCharacters(in: .whitespaces)
                if line.isEmpty { continue }
            }
            let looksLikeCidr = line.contains("/")
                || (line.range(of: "^\\d+\\.\\d+\\.\\d+\\.\\d+$", options: .regularExpression) != nil)
            if looksLikeCidr {
                if isValidCidrRule(line), !cfg.cidrRules.contains(where: { $0.cidr == line }) {
                    cfg.cidrRules.append(CidrRule(cidr: line, note: "批量导入", isEnabled: true))
                    added += 1
                } else { skipped += 1 }
            } else {
                let d = line.lowercased()
                if isValidDomainRule(d), !cfg.domainRules.contains(where: { $0.domain == d }) {
                    cfg.domainRules.append(DomainRule(domain: d, note: "批量导入", isEnabled: true))
                    added += 1
                } else { skipped += 1 }
            }
        }
        sheet.sheetParent?.endSheet(sheet)
        if added == 0 {
            showInfo("导入结果", "没有导入任何新规则（跳过 \(skipped) 条无效/重复）")
        } else {
            postConfig(cfg) { _ in }
        }
    }

    @objc func copyPac() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString("http://127.0.0.1:\(kDaemonPort)/proxy.pac", forType: .string)
    }

    @objc func openDocs() {
        if let url = Bundle.main.url(forResource: "使用说明", withExtension: "txt") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: 日志窗口

    @objc func showLogWindow() {
        if let w = logWindow {
            w.makeKeyAndOrderFront(nil)
            fetchLog()
            return
        }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 440),
                         styleMask: [.titled, .closable],
                         backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.title = "守护进程日志（daemon.log）"
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 760, height: 440))
        let scroll = NSScrollView(frame: NSRect(x: 16, y: 54, width: 728, height: 370))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let tv = NSTextView(frame: scroll.bounds)
        tv.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        tv.isEditable = false
        tv.autoresizingMask = [.width]
        scroll.documentView = tv
        v.addSubview(scroll)
        let refreshB = makeButton("刷新", #selector(fetchLog(_:)), self)
        refreshB.frame = NSRect(x: 640, y: 14, width: 90, height: 28)
        v.addSubview(refreshB)
        w.contentView = v
        w.center()
        logWindow = w
        logTextView = tv
        w.makeKeyAndOrderFront(nil)
        fetchLog()
    }

    @objc func fetchLog(_ sender: Any? = nil) {
        apiGet("/api/log?bytes=65536") { [weak self] code, data in
            guard let self = self, let tv = self.logTextView else { return }
            if code == 200, let data = data, let s = String(data: data, encoding: .utf8) {
                tv.string = s
                tv.scrollRangeToVisible(NSRange(location: (s as NSString).length, length: 0))
            } else {
                tv.string = "无法读取日志（守护进程未运行）"
            }
        }
    }

    // MARK: 表格数据源

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
        guard row < rows.count, let id = tableColumn?.identifier.rawValue else { return nil }
        let r = rows[row]
        switch id {
        case "enabled": return r.enabled
        case "kind": return r.kind
        case "value": return r.value
        case "note": return r.note
        default: return nil
        }
    }

    func tableView(_ tableView: NSTableView, setObjectValue object: Any?, for tableColumn: NSTableColumn?, row: Int) {
        guard row < rows.count, let id = tableColumn?.identifier.rawValue, id == "enabled",
              let newVal = object as? Bool else { return }
        var cfg = currentCfg
        let r = rows[row]
        if r.isCidr { cfg.cidrRules[r.index].isEnabled = newVal }
        else { cfg.domainRules[r.index].isEnabled = newVal }
        postConfig(cfg)
    }
}

// MARK: - 启动

/// 全局强引用：NSApplication.delegate 是 weak，局部变量在 -O 优化下会被提前
/// 释放，导致菜单 target 变成僵尸对象（SIGSEGV）。必须在此长期持有。
var gAppDelegate: AppDelegate? = nil

@main
struct SRAppEntry {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        gAppDelegate = delegate          // 强持有，防止释放
        app.delegate = delegate
        app.setActivationPolicy(.accessory)  // LSUIElement 菜单栏应用
        app.run()
    }
}
