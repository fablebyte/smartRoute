// ============================================================================
// DaemonMain.swift —— SmartRoute Lite 守护进程
//
// 职责（全程不修改系统路由表）：
//   1. 监听 127.0.0.1:51901：动态 PAC + 本地控制 API
//   2. 内建分流代理 127.0.0.1:51902：SOCKS5，出站 socket 绑定指定网卡
//      （内网流量物理走网线，外网 PAC 返回 DIRECT 走 Wi-Fi 默认路由）
//   3. networksetup 应用 PAC 为系统代理；可选把 Wi-Fi 服务排首位（服务顺序，非路由）
//   4. 网络环境变化自动重新应用；退出（SIGTERM）自动恢复直连
//   5. 系统代理守卫：定时巡检，Wi-Fi 断开重连后系统代理被重置时自动恢复，用户无感知
//
// 运行形态：用户级 LaunchAgent（com.smartroute.lite.agent，登录自启，无需管理员密码）
// 测试模式：SR_NO_SYSTEM=1 跳过一切系统修改；SR_CONFIG_DIR 覆盖配置目录
// ============================================================================

import Foundation
import Network
import Darwin

let daemonVersion = "1.3.0"
let systemConfigDir = "/Library/Application Support/SmartRouteLite"

// MARK: - 全局状态（全部在 workQueue 上访问）

var cfg: SRLConfig = SRLConfig.default()
var configDirPath = ""
var tokenFilePath = ""
var logFilePath = ""
var pacURLString = ""
var lastApplySummary = "尚未执行"
var proxyAppliedOn = false
var latestPath: NWPath?              // 供分流代理选择网卡

let workQueue = DispatchQueue(label: "com.smartroute.lite.daemon.work")
let splitQueue = DispatchQueue(label: "com.smartroute.lite.daemon.split")
let applyQueue = DispatchQueue(label: "com.smartroute.lite.daemon.apply")  // networksetup 慢操作专用，避免拖慢 status API
let monitorQueue = DispatchQueue(label: "com.smartroute.lite.daemon.monitor")
var pendingReapply: DispatchWorkItem?

// MARK: - 日志

func nowStamp() -> String {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    f.timeZone = TimeZone.current
    return f.string(from: Date())
}

func rotateLogIfNeeded() {
    let path = logFilePath
    let fm = FileManager.default
    guard let attrs = try? fm.attributesOfItem(atPath: path),
          let size = attrs[.size] as? Int, size > 512 * 1024 else { return }
    if let data = fm.contents(atPath: path) {
        let keep = data.count > 256 * 1024 ? data.suffix(256 * 1024) : data
        try? keep.write(to: URL(fileURLWithPath: path))
    }
}

func log(_ msg: String) {
    let line = "[\(nowStamp())] \(msg)\n"
    print(line, terminator: "")
    let path = logFilePath
    if !FileManager.default.fileExists(atPath: path) {
        FileManager.default.createFile(atPath: path, contents: nil, attributes: nil)
    }
    if let fh = FileHandle(forWritingAtPath: path) {
        fh.seekToEndOfFile()
        fh.write(line.data(using: .utf8)!)
        try? fh.close()
        rotateLogIfNeeded()
    }
}

// MARK: - 配置目录与令牌

func resolveConfigDir() -> String {
    let env = ProcessInfo.processInfo.environment
    if let dir = env["SR_CONFIG_DIR"], !dir.isEmpty { return dir }
    // 仅 root 运行时使用系统目录；用户级 LaunchAgent 使用用户目录
    if getuid() == 0 {
        let fm = FileManager.default
        if !fm.fileExists(atPath: systemConfigDir) {
            do {
                try fm.createDirectory(atPath: systemConfigDir,
                                       withIntermediateDirectories: true,
                                       attributes: [FileAttributeKey.posixPermissions: 0o775])
                return systemConfigDir
            } catch {
                log("系统配置目录不可写(\(error.localizedDescription))，回退用户目录")
            }
        } else if fm.isWritableFile(atPath: systemConfigDir) {
            return systemConfigDir
        }
    }
    return NSHomeDirectory() + "/Library/Application Support/SmartRouteLite"
}

func ensureToken() {
    if currentToken().isEmpty {
        let token = UUID().uuidString
        try? token.write(toFile: tokenFilePath, atomically: true, encoding: .utf8)
        if getuid() == 0 {
            _ = runCmd("/usr/sbin/chown", ["root:admin", tokenFilePath])
            _ = runCmd("/bin/chmod", ["640", tokenFilePath])
        }
        log("已生成访问令牌: \(tokenFilePath)")
    }
}

func currentToken() -> String {
    guard let s = try? String(contentsOfFile: tokenFilePath, encoding: .utf8) else { return "" }
    return s.trimmingCharacters(in: .whitespacesAndNewlines)
}

// MARK: - 配置读写

func loadConfig() {
    let path = configDirPath + "/config.json"
    if let data = FileManager.default.contents(atPath: path) {
        do {
            cfg = try JSONDecoder().decode(SRLConfig.self, from: data)
        } catch {
            log("配置解析失败(\(error.localizedDescription))，使用默认配置")
            cfg = SRLConfig.default()
        }
    } else {
        cfg = SRLConfig.default()
        saveConfig()
        log("首次运行，已写入默认配置")
    }
    cfg.listenPort = kApiPortDefault
    cfg.splitProxyPort = kSplitProxyPort
}

func saveConfig() {
    let path = configDirPath + "/config.json"
    do {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try enc.encode(cfg)
        let tmp = path + ".tmp"
        try data.write(to: URL(fileURLWithPath: tmp))
        _ = try FileManager.default.replaceItemAt(URL(fileURLWithPath: path),
                                                  withItemAt: URL(fileURLWithPath: tmp))
    } catch {
        log("配置保存失败: \(error.localizedDescription)")
    }
}

// MARK: - 进程调用

@discardableResult
func runCmd(_ bin: String, _ args: [String]) -> (ok: Bool, err: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: bin)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    do {
        try p.run()
    } catch {
        return (false, "启动失败: \(error.localizedDescription)")
    }
    p.waitUntilExit()
    let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    return (p.terminationStatus == 0, out.trimmingCharacters(in: .whitespacesAndNewlines))
}

/// 枚举网络服务（跳过禁用服务与说明行）
func networkServices() -> [String] {
    let (ok, out) = runCmd("/usr/sbin/networksetup", ["-listallnetworkservices"])
    guard ok else { return [] }
    var result: [String] = []
    for line in out.split(separator: "\n") {
        let s = line.trimmingCharacters(in: .whitespaces)
        if s.isEmpty { continue }
        if s.hasPrefix("An asterisk") { continue }
        if s.hasPrefix("*") { continue }
        result.append(s)
    }
    return result
}

// MARK: - 网卡信息

/// 接口名 → IPv4 地址（跳过回环）
func interfaceIPv4Map() -> [String: String] {
    var out: [String: String] = [:]
    var ifaddr: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return out }
    defer { freeifaddrs(first) }
    var ptr: UnsafeMutablePointer<ifaddrs>? = first
    while let p = ptr {
        let ifa = p.pointee
        if let sa = ifa.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) {
            var addr = sockaddr_in()
            memcpy(&addr, sa, MemoryLayout<sockaddr_in>.size)
            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            var inaddr = addr.sin_addr
            inet_ntop(AF_INET, &inaddr, &buf, socklen_t(INET_ADDRSTRLEN))
            let name = String(cString: ifa.ifa_name)
            let ip = String(cString: buf)
            if name != "lo0", out[name] == nil { out[name] = ip }
        }
        ptr = p.pointee.ifa_next
    }
    return out
}

/// 设备名 → 硬件端口名（如 en0 → "Wi-Fi"，en5 → "USB 10/100/1000 LAN"）
func hardwarePortMap() -> [String: String] {
    let (_, out) = runCmd("/usr/sbin/networksetup", ["-listallhardwareports"])
    guard !out.isEmpty else { return [:] }
    var map: [String: String] = [:]
    var currentPort = ""
    for line in out.split(separator: "\n") {
        let s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("Hardware Port:") {
            currentPort = s.replacingOccurrences(of: "Hardware Port:", with: "").trimmingCharacters(in: .whitespaces)
        } else if s.hasPrefix("Device:") {
            let dev = s.replacingOccurrences(of: "Device:", with: "").trimmingCharacters(in: .whitespaces)
            if !dev.isEmpty { map[dev] = currentPort }
        }
    }
    return map
}

func classifyInterface(_ device: String, _ portMap: [String: String]) -> String {
    let port = portMap[device] ?? ""
    let p = port.lowercased()
    if p.contains("wifi") || p.contains("wi-fi") || p.contains("airdrop") { return "Wi-Fi" }
    if p.contains("ethernet") || p.contains("lan") || p.contains("thunderbolt") { return "网线" }
    return "其他"
}

/// 活动接口列表（含类型与 IPv4），用于 UI 展示
func activeInterfacesInfo() -> [[String: String]] {
    let ipMap = interfaceIPv4Map()
    let portMap = hardwarePortMap()
    var result: [[String: String]] = []
    var seen = Set<String>()

    func push(_ name: String) {
        guard !name.isEmpty, name != "lo0", seen.insert(name).inserted else { return }
        result.append(["name": name,
                       "type": classifyInterface(name, portMap),
                       "ipv4": ipMap[name] ?? ""])
    }

    if let path = latestPath {
        for ifc in path.availableInterfaces {
            push(ifc.name)
        }
    }
    // NWPath 里没有的接口（比如刚插上的网线）也补进来
    for name in ipMap.keys { push(name) }
    return result
}

// MARK: - Wi-Fi 服务优先（服务顺序调整，非路由表操作）

func prioritizeWifiIfNeeded() -> String {
    guard cfg.wifiFirst else { return "wifiFirst=false，跳过服务排序" }
    let (_, orderOut) = runCmd("/usr/sbin/networksetup", ["-listnetworkserviceorder"])
    guard !orderOut.isEmpty else { return "读取服务顺序失败" }

    // 解析 "(N) 服务名 (Hardware Port: X, Device: enY)"
    struct Svc { var name: String; var device: String }
    var services: [Svc] = []
    let pattern = "^\\(\\d+\\)\\s+(.+?)\\s+\\(Hardware Port: .*, Device: ([A-Za-z0-9*]+)\\)\\s*$"
    for line in orderOut.split(separator: "\n") {
        let s = line.trimmingCharacters(in: .whitespaces)
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let r1 = Range(m.range(at: 1), in: s),
              let r2 = Range(m.range(at: 2), in: s) else { continue }
        services.append(Svc(name: String(s[r1]), device: String(s[r2])))
    }
    guard !services.isEmpty else { return "未解析到网络服务" }

    // 目标 Wi-Fi 设备：硬件端口为 Wi-Fi 的接口，回退 en0
    var wifiDevice = "en0"
    let portMap = hardwarePortMap()
    for (dev, port) in portMap where port.lowercased().contains("wi-fi") || port.lowercased().contains("wifi") {
        wifiDevice = dev
        break
    }
    guard let idx = services.firstIndex(where: { $0.device == wifiDevice }) else {
        return "未找到 Wi-Fi 服务(\(wifiDevice))，跳过排序"
    }
    if idx == 0 { return "Wi-Fi 已是首位服务，无需调整" }
    var ordered = [services[idx]]
    for (i, s) in services.enumerated() where i != idx { ordered.append(s) }
    var args = ["-ordernetworkservices"]
    args.append(contentsOf: ordered.map { $0.name })
    let (okFlag, errOut) = runCmd("/usr/sbin/networksetup", args)
    if okFlag {
        log("已将 Wi-Fi 服务(\(services[idx].name))调整到首位（服务顺序，非路由表）")
        return "Wi-Fi 已调至首位服务"
    }
    return "服务排序失败: \(errOut)"
}

// MARK: - 系统代理应用（绝不涉及路由表）

func applySystemProxy(on: Bool) -> String {
    let noSys = ProcessInfo.processInfo.environment["SR_NO_SYSTEM"] == "1"
    if noSys {
        lastApplySummary = on ? "已跳过系统代理修改（测试模式 SR_NO_SYSTEM）" : "已跳过（测试模式）"
        proxyAppliedOn = on
        log("SR_NO_SYSTEM=1，跳过系统代理修改: \(on ? "开启" : "关闭")")
        return lastApplySummary
    }
    // 慢操作（networksetup）放到独立队列，status API 不被拖慢
    let summary = applyQueue.sync { runApplyOperations(on: on) }
    lastApplySummary = summary
    proxyAppliedOn = on
    return summary
}

/// 在 applyQueue 上执行的实际代理操作
private func runApplyOperations(on: Bool) -> String {
    let services = networkServices()
    guard !services.isEmpty else {
        log("应用代理失败: 未找到网络服务")
        return "未找到网络服务"
    }
    if on {
        _ = prioritizeWifiIfNeeded()
    }
    var okCount = 0
    var failList: [String] = []
    for svc in services {
        var okFlag = true
        if on {
            let r1 = runCmd("/usr/sbin/networksetup", ["-setautoproxyurl", svc, pacURLString])
            let r2 = runCmd("/usr/sbin/networksetup", ["-setautoproxystate", svc, "on"])
            var bypassArgs = ["-setproxybypassdomains", svc]
            bypassArgs.append(contentsOf: cfg.bypassDomains)
            let r3 = runCmd("/usr/sbin/networksetup", bypassArgs)
            okFlag = r1.ok && r2.ok && r3.ok
        } else {
            let r = runCmd("/usr/sbin/networksetup", ["-setautoproxystate", svc, "off"])
            okFlag = r.ok
        }
        if okFlag { okCount += 1 } else { failList.append(svc) }
    }
    let verb = on ? "开启" : "关闭"
    let summary = on
        ? "已在 \(okCount)/\(services.count) 个网络服务\(verb)分流 PAC；失败: \(failList.isEmpty ? "无" : failList.joined(separator: ","))"
        : "已在 \(okCount)/\(services.count) 个网络服务恢复直连；失败: \(failList.isEmpty ? "无" : failList.joined(separator: ","))"
    log("系统代理\(verb)完成: \(summary)")
    return summary
}

// MARK: - HTTP 基础设施

struct HTTPRequest {
    var method: String
    var path: String
    var query: [String: String]
    var headers: [String: String]
    var body: Data
}

struct HTTPResponse {
    var status: Int
    var contentType: String
    var body: Data
    init(status: Int, contentType: String, body: Data) {
        self.status = status
        self.contentType = contentType
        self.body = body
    }
    static func text(_ s: String, status: Int = 200, type: String = "text/plain; charset=utf-8") -> HTTPResponse {
        HTTPResponse(status: status, contentType: type, body: s.data(using: .utf8) ?? Data())
    }
    static func json(_ obj: [String: Any], status: Int = 200) -> HTTPResponse {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) else {
            return HTTPResponse.text("{\"ok\":false,\"error\":\"serialize\"}", status: 500, type: "application/json")
        }
        return HTTPResponse(status: status, contentType: "application/json; charset=utf-8", body: data)
    }
}

func parseRequest(_ raw: Data) -> HTTPRequest? {
    guard let headEnd = raw.range(of: Data("\r\n\r\n".utf8)) else { return nil }
    let headData = raw.subdata(in: 0..<headEnd.lowerBound)
    guard let head = String(data: headData, encoding: .utf8) else { return nil }
    let lines = head.components(separatedBy: "\r\n")
    guard let reqLine = lines.first else { return nil }
    let parts = reqLine.split(separator: " ")
    guard parts.count >= 2 else { return nil }
    let method = String(parts[0]).uppercased()
    let target = String(parts[1])

    var path = target
    var query: [String: String] = [:]
    if let qIdx = target.firstIndex(of: "?") {
        path = String(target[target.startIndex..<qIdx])
        let qs = String(target[target.index(after: qIdx)...])
        for pair in qs.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            if kv.count == 2 {
                query[String(kv[0])] = String(kv[1]).removingPercentEncoding ?? String(kv[0])
            }
        }
    }

    var headers: [String: String] = [:]
    var contentLength = 0
    for line in lines.dropFirst() {
        guard let idx = line.firstIndex(of: ":") else { continue }
        let key = String(line[line.startIndex..<idx]).trimmingCharacters(in: .whitespaces).lowercased()
        let val = String(line[line.index(after: idx)...]).trimmingCharacters(in: .whitespaces)
        headers[key] = val
        if key == "content-length", let n = Int(val) { contentLength = n }
    }
    let bodyStart = headEnd.upperBound
    let totalNeeded = bodyStart + contentLength
    guard raw.count >= totalNeeded else { return nil }
    let body = raw.subdata(in: bodyStart..<min(totalNeeded, raw.count))
    return HTTPRequest(method: method, path: path, query: query, headers: headers, body: body)
}

// MARK: - 路由

func requireAuth(_ req: HTTPRequest) -> HTTPResponse? {
    let supplied = req.headers["x-auth-token"] ?? ""
    let expect = currentToken()
    guard !expect.isEmpty, supplied == expect else {
        log("鉴权失败（令牌缺失或不匹配），路径 \(req.path)")
        return .json(["ok": false, "error": "令牌缺失或不匹配（请从应用发起请求；若仍失败请重启守护进程）"], status: 401)
    }
    return nil
}

func tailLog(maxBytes: Int) -> String {
    guard let data = FileManager.default.contents(atPath: logFilePath) else { return "（暂无日志）" }
    if data.count <= maxBytes {
        return String(data: data, encoding: .utf8) ?? ""
    }
    let slice = data.suffix(maxBytes)
    var s = String(data: slice, encoding: .utf8) ?? ""
    if let idx = s.firstIndex(of: "\n") {
        s = String(s[s.index(after: idx)...])
    }
    return "…（仅显示最近日志）\n" + s
}

func daemonStatusJSON() -> [String: Any] {
    return [
        "ok": true,
        "daemon": "SmartRouteLite",
        "daemonVersion": daemonVersion,
        "isEnabled": cfg.isEnabled,
        "proxyApplied": proxyAppliedOn,
        "pacUrl": pacURLString,
        "configDir": configDirPath,
        "proxyType": cfg.proxy.type,
        "proxyHost": cfg.proxy.host,
        "proxyPort": cfg.proxy.port,
        "nicName": cfg.proxy.nicName,
        "wifiFirst": cfg.wifiFirst,
        "splitProxyPort": cfg.splitProxyPort,
        "interfaces": activeInterfacesInfo(),
        "cidrCount": cfg.cidrRules.count,
        "cidrEnabled": cfg.cidrRules.filter { $0.isEnabled }.count,
        "domainCount": cfg.domainRules.count,
        "domainEnabled": cfg.domainRules.filter { $0.isEnabled }.count,
        "autoSyncOnNetworkChange": cfg.autoSyncOnNetworkChange,
        "watchdog": cfg.watchdog,
        "internetProxy": cfg.internetProxy,
        "lastVerify": lastVerifySummary,
        "lastApply": lastApplySummary,
        "routesTouched": false
    ]
}

func route(_ req: HTTPRequest) -> HTTPResponse {
    switch (req.method, req.path) {
    case ("GET", "/"), ("GET", "/api"):
        return .json([
            "name": "SmartRoute Lite 守护进程",
            "version": daemonVersion,
            "endpoints": ["/proxy.pac", "/api/status", "/api/config", "/api/proxy", "/api/log"],
            "note": "内网走网线（本地分流代理绑定网卡）、外网走 Wi-Fi（DIRECT），不修改系统路由表"
        ])

    case ("GET", "/proxy.pac"):
        return .text(buildPAC(cfg), type: "application/x-ns-proxy-autoconfig")

    case ("GET", "/api/status"):
        return .json(daemonStatusJSON())

    case ("GET", "/api/config"):
        guard let data = try? JSONEncoder().encode(cfg) else {
            return .json(["ok": false, "error": "encode failed"], status: 500)
        }
        return HTTPResponse(status: 200, contentType: "application/json; charset=utf-8", body: data)

    case ("POST", "/api/config"):
        if let denied = requireAuth(req) { return denied }
        do {
            let incoming = try JSONDecoder().decode(SRLConfig.self, from: req.body)
            for r in incoming.cidrRules where !isValidCidrRule(r.cidr) {
                return .json(["ok": false, "error": "非法网段规则: \(r.cidr)"], status: 400)
            }
            for r in incoming.domainRules where !isValidDomainRule(r.domain) {
                return .json(["ok": false, "error": "非法域名规则: \(r.domain)"], status: 400)
            }
            guard ["nic", "socks5", "http"].contains(incoming.proxy.type.lowercased()),
                  isValidNicName(incoming.proxy.nicName) else {
                return .json(["ok": false, "error": "分流出口配置不合法"], status: 400)
            }
            guard isValidInternetProxy(incoming.internetProxy) else {
                return .json(["ok": false, "error": "外网兜底代理格式应为 host:port"], status: 400)
            }
            if incoming.proxy.type.lowercased() != "nic" {
                guard incoming.proxy.port >= 1 && incoming.proxy.port <= 65535,
                      !incoming.proxy.host.trimmingCharacters(in: .whitespaces).isEmpty else {
                    return .json(["ok": false, "error": "外部代理主机/端口不合法"], status: 400)
                }
            }
            let wasEnabled = cfg.isEnabled
            cfg = incoming
            cfg.listenPort = kApiPortDefault
            cfg.splitProxyPort = kSplitProxyPort
            cfg.proxy.type = cfg.proxy.type.lowercased()
            saveConfig()
            log("配置已更新（出口 \(cfg.proxy.type) nic=\(cfg.proxy.nicName)，网段 \(cfg.cidrRules.count) 条 / 域名 \(cfg.domainRules.count) 条）")
            if cfg.isEnabled && !wasEnabled {
                _ = applySystemProxy(on: true)
            } else if !cfg.isEnabled && wasEnabled {
                _ = applySystemProxy(on: false)
            }
            return .json(daemonStatusJSON())
        } catch {
            return .json(["ok": false, "error": "配置解析失败: \(error.localizedDescription)"], status: 400)
        }

    case ("POST", "/api/proxy"):
        if let denied = requireAuth(req) { return denied }
        guard let obj = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any],
              let action = obj["action"] as? String else {
            return .json(["ok": false, "error": "缺少 action 字段"], status: 400)
        }
        if action == "on" {
            cfg.isEnabled = true
            saveConfig()
            let summary = applySystemProxy(on: true)
            return .json(daemonStatusJSON().merging(["result": summary]) { _, new in new })
        } else if action == "off" {
            cfg.isEnabled = false
            saveConfig()
            let summary = applySystemProxy(on: false)
            return .json(daemonStatusJSON().merging(["result": summary]) { _, new in new })
        }
        return .json(["ok": false, "error": "action 仅支持 on/off"], status: 400)

    case ("GET", "/api/log"):
        let n = Int(req.query["bytes"] ?? "") ?? 65536
        return .text(tailLog(maxBytes: max(1024, min(262144, n))))

    default:
        if req.method != "GET" && req.method != "POST" {
            return .json(["ok": false, "error": "method not allowed"], status: 405)
        }
        return .json(["ok": false, "error": "not found: \(req.path)"], status: 404)
    }
}

// MARK: - 回环 HTTP 服务（PAC/API）

final class LoopbackHTTPServer {
    var listener: NWListener?
    let queue: DispatchQueue
    let port: UInt16
    let router: (HTTPRequest) -> HTTPResponse

    init(port: UInt16, queue: DispatchQueue, router: @escaping (HTTPRequest) -> HTTPResponse) {
        self.port = port
        self.queue = queue
        self.router = router
    }

    func start() {
        startInternal(bindLoopback: true)
    }

    private func startInternal(bindLoopback: Bool) {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        guard let portParam = NWEndpoint.Port(rawValue: port) else {
            log("监听失败: 非法端口 \(port)")
            return
        }
        var listenerOpt: NWListener?
        if bindLoopback {
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: portParam)
            listenerOpt = try? NWListener(using: params)
        } else {
            listenerOpt = try? NWListener(using: params, on: portParam)
        }
        guard let l = listenerOpt else {
            log("监听失败: 端口 \(port) 创建监听器失败（bindLoopback=\(bindLoopback)）")
            if bindLoopback { startInternal(bindLoopback: false) }
            return
        }
        listener = l
        l.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
        l.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                let scope = bindLoopback ? "127.0.0.1:\(self?.port ?? 0)（仅本机回环）" : "0.0.0.0:\(self?.port ?? 0)（仅允许回环来源）"
                log("服务已就绪: \(scope)")
            case .failed(let err):
                log("监听失败: \(err) — 尝试回退绑定方式")
                self?.listener?.cancel()
                self?.listener = nil
                if bindLoopback { self?.startInternal(bindLoopback: false) }
            default:
                break
            }
        }
        l.start(queue: queue)
    }

    private func isLoopback(_ conn: NWConnection) -> Bool {
        guard let remote = conn.currentPath?.remoteEndpoint else { return false }
        if case let .hostPort(host, _) = remote {
            switch host {
            case .ipv4(let v4): return v4.rawValue.first == 127
            case .ipv6(let v6): return v6.rawValue.starts(with: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1])
            default: return false
            }
        }
        return false
    }

    private func accept(_ conn: NWConnection) {
        conn.start(queue: queue)
        receive(conn, accumulated: Data())
    }

    private func receive(_ conn: NWConnection, accumulated: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self = self else { conn.cancel(); return }
            if let data = data {
                var acc = accumulated
                acc.append(data)
                if let req = parseRequest(acc) {
                    if !self.isLoopback(conn) {
                        log("拒绝非本机连接")
                        conn.cancel()
                        return
                    }
                    self.send(conn, self.router(req))
                    return
                }
                if acc.count > 1_048_576 {
                    self.send(conn, .json(["ok": false, "error": "request too large"], status: 400))
                    return
                }
                self.receive(conn, accumulated: acc)
                return
            }
            if isComplete || error != nil { conn.cancel() }
        }
    }

    private func send(_ conn: NWConnection, _ resp: HTTPResponse) {
        let reasons: [Int: String] = [200: "OK", 400: "Bad Request", 401: "Unauthorized",
                                      403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed",
                                      500: "Internal Server Error"]
        var head = "HTTP/1.1 \(resp.status) \(reasons[resp.status] ?? "OK")\r\n"
        head += "Content-Type: \(resp.contentType)\r\n"
        head += "Content-Length: \(resp.body.count)\r\n"
        head += "Connection: close\r\n\r\n"
        var payload = head.data(using: .utf8)!
        payload.append(resp.body)
        conn.send(content: payload, completion: .contentProcessed { _ in conn.cancel() })
    }
}

// MARK: - 内建分流代理（SOCKS5，出站绑定指定网卡）

/// 单个 SOCKS5 连接会话
final class SplitSession {
    let client: NWConnection
    let proxy: SplitProxy
    var upstream: NWConnection?
    var timeoutItem: DispatchWorkItem?

    init(client: NWConnection, proxy: SplitProxy) {
        self.client = client
        self.proxy = proxy
    }

    func start() {
        proxy.logSplit("新会话进入")
        client.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .cancelled:
                self.proxy.logSplit("会话结束(cancelled)")
                self.proxy.endSession(self)
            case .failed(let e):
                self.proxy.logSplit("会话结束(failed:\(e))")
                self.proxy.endSession(self)
            default:
                break
            }
        }
        client.start(queue: proxy.queue)
        readGreeting(Data())
    }

    func fail(code: UInt8, reason: String) {
        proxy.logSplit("SOCKS5 失败(\(reason))")
        let reply = Data([0x05, code, 0x00, 0x01, 0, 0, 0, 0, 0, 0])
        client.send(content: reply, completion: .contentProcessed { [weak self] _ in
            self?.end()
        })
    }

    func succeedAndRelay() {
        timeoutItem?.cancel()
        let reply = Data([0x05, 0x00, 0x00, 0x01, 0, 0, 0, 0, 0, 0])
        client.send(content: reply, completion: .contentProcessed { [weak self] _ in
            guard let self = self, let up = self.upstream else { return }
            self.relay(self.client, up)
        })
    }

    func relay(_ a: NWConnection, _ b: NWConnection) {
        pump(a, b)
        pump(b, a)
    }

    func pump(_ from: NWConnection, _ to: NWConnection) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self = self else { from.cancel(); to.cancel(); return }
            if let data = data, !data.isEmpty {
                to.send(content: data, completion: .contentProcessed { err in
                    if err == nil {
                        self.pump(from, to)
                    } else {
                        self.end()
                    }
                })
            } else if isComplete || error != nil {
                self.end()
            } else {
                self.pump(from, to)
            }
        }
    }

    func end() {
        timeoutItem?.cancel()
        client.cancel()
        upstream?.cancel()
        proxy.endSession(self)
    }

    func readGreeting(_ acc: Data) {
        client.receive(minimumIncompleteLength: 1, maximumLength: 512) { [weak self] data, _, isComplete, _ in
            guard let self = self else { return }
            guard let data = data else { self.proxy.logSplit("greeting receive data=nil"); self.client.cancel(); return }
            var buf = acc
            buf.append(data)
            self.proxy.logSplit("收到问候 \(buf.count) 字节")
            guard buf.count >= 2 else {
                if isComplete { self.client.cancel() } else { self.readGreeting(buf) }
                return
            }
            let ver = buf[0]
            let nmethods = Int(buf[1])
            guard ver == 5, buf.count >= 2 + nmethods else {
                if buf.count > 64 || (isComplete && buf.count >= 2) {
                    self.fail(code: 0x01, reason: "greeting 非法")
                } else if isComplete {
                    self.client.cancel()
                } else {
                    self.readGreeting(buf)
                }
                return
            }
            let methods = buf.subdata(in: 2..<(2 + nmethods))
            let consumed = 2 + nmethods
            guard methods.contains(0x00) else {
                self.fail(code: 0xFF, reason: "客户端不接受无鉴权"); return
            }
            // 回应：无需鉴权。注意：同一分段可能已带有 CONNECT 请求，必须把剩余字节传下去
            let leftover = consumed < buf.count ? buf.subdata(in: consumed..<buf.count) : Data()
            self.client.send(content: Data([0x05, 0x00]), completion: .contentProcessed { _ in
                self.readRequest(leftover)
            })
        }
    }

    func readRequest(_ acc: Data) {
        client.receive(minimumIncompleteLength: acc.isEmpty ? 1 : 0, maximumLength: 4096) { [weak self] data, _, isComplete, _ in
            guard let self = self else { return }
            guard let data = data else { self.proxy.logSplit("request receive data=nil isComplete=\(isComplete)"); self.client.cancel(); return }
            var buf = acc
            buf.append(data)
            self.proxy.logSplit("readRequest 收到 \(buf.count) 字节")
            guard buf.count >= 4 else {
                if isComplete { self.client.cancel() } else { self.readRequest(buf) }
                return
            }
            guard buf[0] == 5, buf[1] == 1 else {   // CONNECT only
                self.fail(code: 0x07, reason: "仅支持 CONNECT"); return
            }
            let atyp = buf[3]
            var hostEndpointHost: NWEndpoint.Host?
            var portBytesStart = 0

            switch atyp {
            case 1:  // IPv4
                guard buf.count >= 10 else {
                    if isComplete { self.client.cancel() } else { self.readRequest(buf) }
                    return
                }
                guard let v4 = IPv4Address(buf.subdata(in: 4..<8)) else {
                    self.fail(code: 0x08, reason: "IPv4 解析失败"); return
                }
                hostEndpointHost = .ipv4(v4)
                portBytesStart = 8
            case 3:  // 域名
                let dlen = Int(buf[4])
                guard buf.count >= 5 + dlen + 2 else {
                    if isComplete { self.client.cancel() } else { self.readRequest(buf) }
                    return
                }
                let domain = String(data: buf.subdata(in: 5..<(5 + dlen)), encoding: .utf8) ?? ""
                hostEndpointHost = NWEndpoint.Host(stringLiteral: domain)
                portBytesStart = 5 + dlen
            case 4:  // IPv6
                guard buf.count >= 22 else {
                    if isComplete { self.client.cancel() } else { self.readRequest(buf) }
                    return
                }
                guard let v6 = IPv6Address(buf.subdata(in: 4..<20)) else {
                    self.fail(code: 0x08, reason: "IPv6 解析失败"); return
                }
                hostEndpointHost = .ipv6(v6)
                portBytesStart = 20
            default:
                self.fail(code: 0x08, reason: "不支持的地址类型"); return
            }

            let portHi = Int(buf[portBytesStart])
            let portLo = Int(buf[portBytesStart + 1])
            let port = UInt16(portHi << 8 | portLo)
            guard let host = hostEndpointHost, let portParam = NWEndpoint.Port(rawValue: port) else {
                self.fail(code: 0x08, reason: "目标解析失败"); return
            }

            self.connectUpstream(host: host, port: portParam)
        }
    }

    func connectUpstream(host: NWEndpoint.Host, port: NWEndpoint.Port) {
        let proxy = self.proxy
        let params = NWParameters.tcp
        applyNicBinding(params)

        let endpoint = NWEndpoint.hostPort(host: host, port: port)
        let up = NWConnection(to: endpoint, using: params)
        upstream = up

        // 连接超时保护
        let wi = DispatchWorkItem { [weak self] in
            guard let self = self, self.upstream === up else { return }
            self.proxy.logSplit("上游连接超时: \(host):\(port)（网卡绑定出口可能不可达）")
            self.fail(code: 0x03, reason: "connect timeout")
        }
        timeoutItem = wi
        proxy.queue.asyncAfter(deadline: .now() + 10, execute: wi)

        up.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .setup:
                proxy.logSplit("上游 .setup: \(host):\(port)")
            case .preparing:
                proxy.logSplit("上游 .preparing: \(host):\(port)")
            case .waiting(let err):
                proxy.logSplit("上游 .waiting: \(host):\(port) — \(err)")
            case .ready:
                proxy.logSplit("已建链: \(host):\(port) ← 绑定网卡出口")
                self.succeedAndRelay()
            case .failed(let err):
                proxy.logSplit("上游失败: \(host):\(port) — \(err)")
                self.fail(code: 0x03, reason: "upstream failed")
            default:
                break
            }
        }
        up.start(queue: proxy.queue)
    }

    func applyNicBinding(_ params: NWParameters) {
        let name = cfg.proxy.nicName
        proxy.logSplit("applyNicBinding: name=\(name)")
        if name == "none" {
            proxy.logSplit("诊断模式：上游不做网卡绑定")
            return
        }
        if name == "auto" {
            params.requiredInterfaceType = .wiredEthernet
        } else if let path = latestPath,
                  let ifc = path.availableInterfaces.first(where: { $0.name == name }) {
            params.requiredInterface = ifc
        } else {
            proxy.logSplit("指定网卡 \(name) 当前不可用，回退有线网卡")
            params.requiredInterfaceType = .wiredEthernet
        }
    }
}

final class SplitProxy {
    var listener: NWListener?
    let queue: DispatchQueue
    let port: UInt16
    // 关键：必须强持有所有活跃会话，否则 session 在 start() 后被 ARC 释放，
    // 连接无人读取、SOCKS5 握手永远不回
    private var sessions: [SplitSession] = []

    init(port: UInt16, queue: DispatchQueue) {
        self.port = port
        self.queue = queue
    }

    func addSession(_ s: SplitSession) {
        queue.async { self.sessions.append(s) }
    }

    func endSession(_ s: SplitSession) {
        queue.async { self.sessions.removeAll { $0 === s } }
    }

    func logSplit(_ msg: String) {
        log("[分流代理] \(msg)")
    }

    func start() {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        guard let portParam = NWEndpoint.Port(rawValue: port) else { return }
        // 仅本机回环可连
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: portParam)
        guard let l = try? NWListener(using: params) else {
            logSplit("监听失败: 端口 \(port)")
            return
        }
        listener = l
        l.newConnectionHandler = { [weak self] conn in
            guard let self = self else { conn.cancel(); return }
            let session = SplitSession(client: conn, proxy: self)
            self.addSession(session)
            session.start()
        }
        l.stateUpdateHandler = { [weak self] state in
            if case .ready = state {
                self?.logSplit("已就绪: 127.0.0.1:\(self?.port ?? 0)（出站绑定网线网卡）")
            }
        }
        l.start(queue: queue)
    }
}

// 全局强持有：NWListener 等在最后一次使用后会被 ARC 释放，必须常驻引用
var gHttpServer: LoopbackHTTPServer?
var gSplitProxy: SplitProxy?

// MARK: - 网络变化监听

let pathMonitor = NWPathMonitor()

func scheduleReapply() {
    guard cfg.isEnabled, cfg.autoSyncOnNetworkChange else { return }
    pendingReapply?.cancel()
    let wi = DispatchWorkItem {
        guard cfg.isEnabled else { return }
        // 校验式自愈：PAC 没漂移就什么都不写，Wi-Fi 断开/重连做到无感知
        let drifted = applyQueue.sync { proxyStateDrifted() }
        if drifted {
            log("网络变化导致系统代理漂移，重新应用分流 PAC")
            _ = applySystemProxy(on: true)
        } else {
            log("网络变化校验：分流 PAC 正常，无需重写")
        }
    }
    pendingReapply = wi
    workQueue.asyncAfter(deadline: .now() + 1, execute: wi)
}

/// 校验所有网络服务的 PAC 是否漂移（被外部工具改掉/关闭）
func proxyStateDrifted() -> Bool {
    for svc in networkServices() {
        let (_, out) = runCmd("/usr/sbin/networksetup", ["-getautoproxyurl", svc])
        if !out.contains(pacURLString) || !out.lowercased().contains("enabled: yes") {
            if out.contains("7897") || out.contains("7890") {
                log("检测到 Clash 系统代理接管了 \(svc)——请在 Clash 关闭「系统代理」开关；分流 PAC 已把外网流量转发给 Clash(7897)，两者可共存")
            } else {
                log("检测到 \(svc) 系统代理漂移: \(out.replacingOccurrences(of: "\n", with: " "))")
            }
            return true
        }
    }
    return false
}

/// 看门狗：周期校验，外部修改自动恢复
var watchdogTimer: DispatchSourceTimer?
var lastVerifySummary = "尚未校验"

func startWatchdog() {
    let t = DispatchSource.makeTimerSource(queue: applyQueue)
    t.schedule(deadline: .now() + 15, repeating: 10)
    t.setEventHandler { [weak t] in
        guard t != nil else { return }
        let enabled = workQueue.sync { cfg.isEnabled }
        let wdOn = workQueue.sync { cfg.watchdog }
        guard enabled, wdOn else { return }
        if proxyStateDrifted() {
            log("检测到系统代理被外部修改（其他代理工具等），自动恢复分流")
            let summary = applyQueue.sync { runApplyOperations(on: true) }
            workQueue.async {
                lastApplySummary = summary
                proxyAppliedOn = true
            }
            lastVerifySummary = "[\(nowStamp())] 已自愈"
        } else {
            lastVerifySummary = "[\(nowStamp())] 校验正常"
        }
    }
    t.resume()
    watchdogTimer = t
}

// MARK: - 启动与退出

func gracefulShutdown() {
    log("收到退出信号，开始善后…")
    if proxyAppliedOn {
        _ = applySystemProxy(on: false)
    }
    exit(0)
}

var signalSources: [DispatchSourceSignal] = []

func installSignalHandlers() {
    for sig in [SIGTERM, SIGINT] {
        signal(sig, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: sig, queue: workQueue)
        src.setEventHandler { gracefulShutdown() }
        src.resume()
        signalSources.append(src)
    }
}

// MARK: - main

@main
struct SRDaemonEntry {
    static func main() {
        configDirPath = resolveConfigDir()
        tokenFilePath = configDirPath + "/authtoken"
        logFilePath = configDirPath + "/daemon.log"
        pacURLString = "http://127.0.0.1:\(kApiPortDefault)/proxy.pac"

        log("SmartRoute Lite 守护进程 v\(daemonVersion) 启动（uid=\(getuid())，配置目录: \(configDirPath)）")
        if ProcessInfo.processInfo.environment["SR_NO_SYSTEM"] == "1" {
            log("⚠️ 测试模式 SR_NO_SYSTEM=1：不会修改任何系统代理/路由设置")
        }
        loadConfig()
        ensureToken()

        installSignalHandlers()

        // PAC/API 服务
        let server = LoopbackHTTPServer(port: UInt16(kApiPortDefault), queue: workQueue, router: route)
        gHttpServer = server
        server.start()

        // 内建分流代理（绑定网线网卡出口）
        let split = SplitProxy(port: UInt16(kSplitProxyPort), queue: splitQueue)
        gSplitProxy = split
        split.start()

        pathMonitor.pathUpdateHandler = { path in
            workQueue.async {
                latestPath = path
                scheduleReapply()
            }
        }
        pathMonitor.start(queue: monitorQueue)

        startWatchdog()

        // 启动后按配置恢复分流状态
        workQueue.asyncAfter(deadline: .now() + 1.5) {
            if cfg.isEnabled {
                log("按配置恢复分流（isEnabled=true）")
                _ = applySystemProxy(on: true)
            }
        }

        log("守护进程启动完成。PAC: \(pacURLString)  分流代理: 127.0.0.1:\(kSplitProxyPort)")
        dispatchMain()
    }
}
