import AppKit
import Darwin
import Foundation

/// A transient view of Verge's local controller. No profile, credential or traffic
/// history is read from disk. Only the selected group's display fields survive.
struct ClashStatus {
    var running = false
    var core = false
    var tun: Bool?
    var mode: String?
    var port: Int?
    var group: String?
    var node: String?
    var routeHint: String?

    private struct Config: Decodable {
        struct Tun: Decodable { let enable: Bool? }
        let mode: String?
        let tun: Tun?
        let port: Int?
        enum CodingKeys: String, CodingKey {
            case mode, tun
            case port = "mixed-port"
        }
    }
    private struct Group: Decodable {
        let name: String
        let type: String
        let now: String?
    }
    private struct Groups: Decodable { let proxies: [Group] }

    static func read() -> Self {
        let running = !NSRunningApplication.runningApplications(
            withBundleIdentifier: "io.github.clash-verge-rev.clash-verge-rev"
        ).isEmpty
        let socket = FileManager.default.temporaryDirectory.appendingPathComponent("verge-mihomo.sock").path
        var info = stat()
        guard lstat(socket, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFSOCK) else { return Self(running: running) }
        func get(_ path: String) -> String? {
            ProcessRunner.output("/usr/bin/curl", [
                "-q", "--silent", "--fail", "--max-time", "1.2", "--max-filesize", "2097152",
                "--noproxy", "*", "--unix-socket", socket, "http://localhost/" + path
            ])
        }
        return parse(running: running, config: get("configs"), groups: get("group"))
    }

    static func parse(running: Bool, config: String?, groups: @autoclosure () -> String?) -> Self {
        var status = Self(running: running)
        let decoder = JSONDecoder()
        guard let config, let data = try? decoder.decode(Config.self, from: Data(config.utf8)),
              data.mode != nil || data.tun?.enable != nil || data.port != nil else { return status }
        status.core = true
        status.mode = data.mode?.lowercased()
        status.tun = data.tun?.enable
        if let port = data.port, (1...65535).contains(port) { status.port = port }
        if status.mode == "direct" {
            status.routeHint = "全部直连"
            return status
        }
        guard status.mode == "rule" || status.mode == "global",
              let raw = groups(), let items = try? decoder.decode(Groups.self, from: Data(raw.utf8)).proxies
        else { return status }
        let candidates = items.filter { item in
            status.mode == "global" ? item.name == "GLOBAL" :
                (item.name != "GLOBAL" && item.type.lowercased() == "selector")
        }
        guard candidates.count == 1, let root = candidates.first else {
            if status.mode == "rule" && !items.isEmpty { status.routeHint = "按规则分组" }
            return status
        }
        // Never present the selected group as the observed path of an arbitrary website.
        status.group = display(root.name)
        var seen = Set<String>()
        var current = root
        while seen.insert(current.name).inserted {
            if current.type.lowercased() == "loadbalance" {
                status.routeHint = "负载均衡"
                return status
            }
            guard let next = current.now, let label = display(next) else { return status }
            let matches = items.filter { $0.name == next }
            if matches.isEmpty {
                switch next {
                case "DIRECT": status.routeHint = "直连"
                case "REJECT", "REJECT-DROP": status.routeHint = "拒绝连接"
                default: status.node = label
                }
                return status
            }
            guard matches.count == 1, let child = matches.first else { return status }
            current = child
        }
        return status
    }

    private static func display(_ value: String) -> String? {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("://"),
              name.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return String(name.prefix(96))
    }
}
