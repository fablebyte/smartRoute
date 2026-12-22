import Foundation

// Only fixed macOS tools and typed argument lists are sent to the authorization dialog.
// No executable, script file or configuration file is loaded by the privileged shell.
enum Admin {
    static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    static func setup(_ verb: String, _ args: [String]) throws -> String {
        guard ["-ordernetworkservices","-setproxybypassdomains"].contains(verb),
              !args.isEmpty, args.allSatisfy({ !$0.isEmpty && !$0.contains(where: { $0.isNewline || $0 == "\0" }) }) else {
            throw Problem("网络服务或代理例外包含无法识别的字符。")
        }
        return "/usr/sbin/networksetup " + verb + " " + args.map(quote).joined(separator: " ")
    }
    static func policy(_ session: Session, restoring: Bool) throws -> [String] {
        var actions = [String]()
        if let change = session.order {
            let names = NetworkDiscovery.serviceOrder()
            let from = restoring ? change.after : change.before
            let to = restoring ? change.before : change.after
            guard !names.isEmpty, Set(from) == Set(to) else { throw Problem("无法核对网络服务列表。") }
            if names == from {
                actions.append(try setup("-ordernetworkservices", to))
            } else if names != to && !restoring { throw Problem("服务顺序已改变，请重新预览。") }
        }
        if let change = session.proxy {
            let current = try Planner.exceptions(session.proxyService)
            let from = restoring ? change.after : change.before
            let to = restoring ? change.before : change.after
            var dest = to
            if current != from && restoring {
                // If another app has changed the list, preserve its additions and remove only ours.
                let ours = Set(change.after).subtracting(change.before)
                dest = current.filter { !ours.contains($0) }
            } else if current != from && current != to { throw Problem("代理例外已变化，请重新预览。") }
            if dest != current {
                actions.append(try setup("-setproxybypassdomains", [session.proxyService] + (dest.isEmpty ? ["Empty"] : dest)))
            }
        }
        return actions
    }
    // netstat formats zero-ending networks with shortened decimal notation.
    // Require a non-scoped, static gateway route with our PROTO2 mark before deleting.
    static let prelude = #"""
    export LC_ALL=C
    export PATH=/usr/bin:/bin:/usr/sbin:/sbin
    set -e
    dual_link_owns_route() {
      /usr/sbin/netstat -rn -f inet | /usr/bin/awk -v ip="$1" -v bits="$2" -v gw="$3" -v dev="$4" '
      $2 == gw && $4 == dev && $3 ~ /U/ && $3 ~ /2/ && $3 ~ /S/ && $3 ~ /G/ && $3 !~ /I/ {
        k=split($1,a,"/"); n=split(a[1],o,"[.]"); prefix=(k==2 ? a[2]+0 : n*8)
        addr=a[1]; for(i=n;i<4;i++) addr=addr ".0"
        if(addr==ip && prefix==bits) found=1
      } END { exit(found ? 0 : 1) }'
    }
    """#
    static func script(_ session: Session, restoring: Bool, policy actions: [String]) throws -> String {
        var parts = [prelude]
        func physical(_ name: String) -> Bool {
            name.hasPrefix("en") && name.utf8.count > 2 && name.utf8.dropFirst(2).allSatisfy { (48...57).contains($0) }
        }
        guard physical(session.profile.wifi), physical(session.profile.lan), session.profile.lan != session.profile.wifi else {
            throw Problem("无法验证网卡名称。")
        }
        if !restoring {
            guard Block.ip(session.wirelessAddress) != nil else { throw Problem("请重新连接 Wi‑Fi 并预览。") }
            parts.append(#"[ "$(/usr/sbin/ipconfig getifaddr \#(session.profile.wifi))" = "\#(session.wirelessAddress)" ] || { echo '热点连接已变化，请重新预览。' >&2; exit 1; }"#)
        }
        if !restoring && !session.owned.isEmpty {
            guard let first = session.owned.first, first.isValid, Block.ip(session.wiredAddress) != nil else {
                throw Problem("请检查有线网关。")
            }
            parts.append(#"[ "$(/usr/sbin/ipconfig getifaddr \#(first.device))" = "\#(session.wiredAddress)" ] || { echo '网卡地址已变化，请重新预览。' >&2; exit 1; }"#)
            parts.append(#"[ "$(/sbin/route -n get \#(first.gateway) | /usr/bin/awk '/interface:/{print $2}')" = "\#(first.device)" ] || { echo '网关出口已变化。' >&2; exit 1; }"#)
        }
        let list = restoring ? Array(session.owned.reversed()) : session.owned
        for spec in list {
            guard spec.isValid, let b = Block(spec.target), spec.device == session.profile.lan, spec.gateway == session.gateway else {
                throw Problem("路由记录不完整，已暂停操作。")
            }
            let args = (b.bits == 32 ? "-host " : "-net ") + b.label + " " + spec.gateway
            let check = "dual_link_owns_route \(b.network) \(b.bits) \(spec.gateway) \(spec.device)"
            if restoring {
                parts.append("if \(check); then /sbin/route -n delete \(args); fi")
            } else {
                parts.append("/sbin/route -n add -proto2 " + args)
                parts.append("\(check) || { echo '\(b.label) 未在 \(spec.device) 生效。' >&2; exit 1; }")
            }
        }
        parts += actions
        if !restoring {
            let targets = session.profile.enabled.flatMap { r in r.block.map { [session.samples[r.target] ?? $0.probe] } ?? session.resolved[r.target] ?? [] }
            guard !targets.isEmpty, targets.allSatisfy({ Block.ip($0) != nil }) else { throw Problem("无法验证目标。") }
            for ip in Set(targets).sorted() {
                parts.append(#"[ "$(/sbin/route -n get \#(ip) | /usr/bin/awk '/interface:/{print $2}')" = "\#(session.profile.lan)" ] || { echo '\#(ip) 的出口不符合预期，请检查 VPN 策略。' >&2; exit 1; }"#)
            }
            parts.append(#"case "$(/sbin/route -n get default | /usr/bin/awk '/interface:/{print $2}')" in \#(session.profile.wifi)|utun*) ;; *) echo '默认出口没有切换到 Wi-Fi。' >&2; exit 1 ;; esac"#)
        }
        return parts.joined(separator: "\n")
    }
    static func recoveryNotes(_ session: Session, rows: [TableRow], order: [String]) -> [String] {
        var notes = [String]()
        if let change = session.order, order != change.before {
            notes.append("网络服务列表或顺序已被其他程序更改，保留了当前顺序。原顺序为 " + change.before.joined(separator: " → "))
        }
        for spec in session.owned where rows.contains(where: { row in
            !row.scoped && row.block.label == spec.target && row.gateway == spec.gateway && !row.matches(spec)
        }) {
            notes.append("\(spec.target) 经 \(spec.gateway) 的路由缺少匹配标记，无法确认归属，已保留。请在「查询地址出口」中核对。")
        }
        return notes
    }
    @discardableResult static func run(_ session: Session, restoring: Bool) throws -> [String] {
        var actions = [String]()
        do { actions = try policy(session, restoring: restoring) }
        catch {
            // Still allow cleanup of our own routes if a service or its proxy is temporarily unavailable.
            if !restoring { throw error }
        }
        let rows = try TableRow.read()
        let remaining = session.owned.filter { spec in rows.contains { $0.matches(spec) } }
        if !restoring {
            guard !session.owned.contains(where: { spec in rows.contains { !$0.scoped && $0.block.label == spec.target } }) else {
                throw Problem("系统已有相同目标的路由，请重新预览。")
            }
            if session.owned.isEmpty && actions.isEmpty {
                guard session.profile.enabled.allSatisfy({ rule in
                    let ips = rule.block.map { [session.samples[rule.target] ?? $0.probe] } ?? session.resolved[rule.target] ?? []
                    return !ips.isEmpty && ips.allSatisfy { NetworkDiscovery.route($0)?.interface == session.profile.lan }
                }) else { throw Problem("直连出口不符合预期。") }
                return []
            }
        }
        if !restoring || !remaining.isEmpty || !actions.isEmpty {
            let source = try script(session, restoring: restoring, policy: actions)
            try authorize(source, restoring: restoring)
        }
        let updated = try TableRow.read()
        for spec in session.owned {
            let present = updated.contains { $0.matches(spec) }
            if restoring == present { throw Problem("\(spec.target) 的系统路由与预期不符。") }
        }
        if !((try policy(session, restoring: restoring)).isEmpty) { throw Problem("系统未保留网络设置。") }
        return restoring ? recoveryNotes(session, rows: updated, order: session.order == nil ? [] : NetworkDiscovery.serviceOrder()) : []
    }
    static func authorize(_ source: String, restoring: Bool) throws {
        let title = restoring ? "双路需要恢复本次修改的网络设置。" : "双路需要应用已预览的分流规则。"
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        // Pass the command as data. Neither names nor user input become AppleScript source.
        proc.arguments = ["-e", """
        on run argv
            do shell script (item 1 of argv) with prompt "\(title)" with administrator privileges
        end run
        """, source]
        let pipe = Pipe()
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = pipe
        try proc.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            if output.contains("(-128)") { throw Problem("已取消管理员授权。") }
            throw Problem("系统操作未完成。\n" + String(output.prefix(700)))
        }
    }
}
