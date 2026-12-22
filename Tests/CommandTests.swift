import Foundation

// Standalone, offline tests. The shell receives fake network utilities and an
// inaccessible PATH. Only the macOS awk parser is used for the generated checks.
@main
struct CommandTests {
    private static let fixtures = #"""
    fake_ipconfig() {
      if [ "$*" = "getifaddr en1" ]; then printf '%s\n' "$TEST_WIFI"; return 0; fi
      [ "$*" = "getifaddr en0" ] || return 2
      printf '%s\n' "$TEST_IP"
    }
    fake_netstat() {
      [ "$*" = "-rn -f inet" ] || return 2
      printf '%s\n' "$TEST_ROWS"
    }
    fake_networksetup() {
      printf 'setup <%s>\n' "$@"
      [ "$TEST_FAILURE" != policy ]
    }
    fake_route() {
      [ "$1" = "-n" ] || return 2
      case "$2" in
        get)
          printf 'lookup %s\n' "$3" >&2
          case "$3" in
            default) printf '  interface: %s\n' "$TEST_DEFAULT" ;;
            192.168.50.254) printf '  interface: %s\n' "$TEST_GATEWAY" ;;
            *) printf '  interface: %s\n' "$TEST_LAN" ;;
          esac
          ;;
        add)
          [ "$3" = "-proto2" ] && [ "$6" = "192.168.50.254" ] || return 2
          [ "$5" != "$TEST_FAILURE" ] || return 19
          printf 'add %s %s\n' "$4" "$5"
          TEST_ROWS="$TEST_ROWS
    $5 $6 $TEST_FLAGS en0"
          ;;
        delete)
          [ "$5" = "192.168.50.254" ] || return 2
          [ "$4" != "$TEST_FAILURE" ] || return 20
          printf 'delete %s %s\n' "$3" "$4"
          ;;
        *) return 2 ;;
      esac
    }
    """#

    private struct Result {
        var status: Int32
        var text: String
        var deletions: [String] {
            text.components(separatedBy: .newlines).filter { $0.hasPrefix("delete ") }
        }
    }

    private static func simulate(_ session: Session, restoring: Bool = false, actions: [String] = [],
                                 env: [String:String] = [:]) throws -> Result {
        let body = try Admin.script(session, restoring: restoring, policy: actions)
            .replacingOccurrences(of: "export PATH=/usr/bin:/bin:/usr/sbin:/sbin", with: "export PATH=/dev/null")
            .replacingOccurrences(of: "/usr/sbin/netstat", with: "fake_netstat")
            .replacingOccurrences(of: "/usr/sbin/ipconfig", with: "fake_ipconfig")
            .replacingOccurrences(of: "/usr/sbin/networksetup", with: "fake_networksetup")
            .replacingOccurrences(of: "/sbin/route", with: "fake_route")
        let check = body.replacingOccurrences(of: "/usr/bin/awk ", with: "")
        guard !check.contains("/sbin"), !check.contains("/bin"), !check.contains("/usr/"),
              !check.contains("PATH=/dev/null:") else {
            throw Problem("Refusing to execute a script with unmatched tools")
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", fixtures + "\n" + body]
        p.standardInput = FileHandle.nullDevice
        p.environment = [
            "PATH": "/dev/null", "TEST_IP":"192.168.50.11", "TEST_WIFI":"172.22.30.10", "TEST_GATEWAY":"en0",
            "TEST_DEFAULT":"en1", "TEST_LAN":"en0", "TEST_FLAGS":"UGSc2"
        ].merging(env) { _, new in new }
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        let log = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return Result(status: p.terminationStatus, text: log)
    }

    private static var count = 0
    private static func check(_ passed: Bool, _ note: String) throws {
        guard passed else { throw Problem("Command test failed — " + note) }
        count += 1
    }

    static func main() throws {
        let gateway = "192.168.50.254"
        let blocks = ["192.168.0.0/16", "10.40.16.0/20", "10.91.2.70"]
        let rules = [RouteRule(target: blocks[0]), RouteRule(target: blocks[1]),
                     RouteRule(target: "work.example.com"), RouteRule(target: "10.0.0.1", enabled: false)]
        let profile = Profile(wifi: "en1", lan: "en0", rules: rules)
        var session = Session(profile: profile,
                              owned: blocks.map { RouteSpec(target: $0, gateway: gateway, device: "en0") },
                              resolved: ["work.example.com": [blocks[2], blocks[2]]],
                              wiredAddress: "192.168.50.11", gateway: gateway)
        session.wirelessAddress = "172.22.30.10"

        let names = ["Pilot's Wi-Fi", "A & B (USB)", "工作网络", #"Office "West" $LANG"#, "*.local"]
        let order = try Admin.setup("-ordernetworkservices", names)
        let success = try simulate(session, actions: [order])
        try check(success.status == 0, success.text)
        try check(success.text.contains("add -net 192.168.0.0/16"), "network syntax")
        try check(success.text.contains("add -host 10.91.2.70"), "host syntax")
        try check(success.text.components(separatedBy: "lookup 10.91.2.70\n").count == 2, "DNS probe deduplication")
        try check(!success.text.contains("lookup 10.0.0.1\n"), "disabled rule")
        let arguments = success.text.components(separatedBy: .newlines).filter { $0.hasPrefix("setup ") }
        try check(arguments == (["-ordernetworkservices"] + names).map { "setup <\($0)>" }, "shell quoting")
        for bad in [[], [""], ["bad\nname"], ["a\0b"]] {
            try check((try? Admin.setup("-ordernetworkservices", bad)) == nil, "reject invalid service name")
        }
        try check(try simulate(session, env: ["TEST_DEFAULT":"utun90"]).status == 0, "VPN default")
        var direct = Session(profile: Profile(wifi:"en1", lan:"en0", rules:[RouteRule(target:"192.168.50.17")]))
        direct.wirelessAddress = session.wirelessAddress
        let directResult = try simulate(direct)
        try check(directResult.status == 0 && !directResult.text.contains("add "), "direct route")

        for failure in [["TEST_IP":"192.168.50.17"], ["TEST_GATEWAY":"en1"], ["TEST_WIFI":""], ["TEST_WIFI":"172.22.30.11"]] {
            let result = try simulate(session, actions: [order], env: failure)
            try check(result.status != 0 && !result.text.contains("add ") && !result.text.contains("setup <"),
                      "preflight mismatch")
        }
        let missing = try simulate(session, actions: [order], env: ["TEST_FLAGS":"UGSc"])
        try check(missing.status != 0 && !missing.text.contains("setup <"), "missing PROTO2 after add")
        let partial = try simulate(session, actions: [order], env: ["TEST_FAILURE":blocks[1]])
        try check(partial.status == 19 && partial.text.contains("add -net 192.168.0.0/16") &&
                  !partial.text.contains("add -host") && !partial.text.contains("setup <"), "partial apply")
        for failure in [["TEST_DEFAULT":"en0"], ["TEST_LAN":"utun90"], ["TEST_FAILURE":"policy"]] {
            try check(try simulate(session, actions: [order], env: failure).status != 0, "unexpected route or failed policy")
        }

        // Both the Swift status check and the restoration shell must agree.
        let good = ["192.168 \(gateway) UGSc2 en0", "10.40.16/20 \(gateway) UGS2 en0", "10.91.2.70 \(gateway) UGHS2 en0"]
        let wrong = [
            "192.168 \(gateway) UGSc en0", "192.168 \(gateway) UGS2I en0",
            "192.168 \(gateway) UG2 en0", "192.168 \(gateway) US2 en0",
            "192.168 \(gateway) UGS2 utun90", "192.168 192.168.50.1 UGS2 en0",
            "192.168.0.0/17 \(gateway) UGS2 en0", "192.169 \(gateway) UGS2 en0"
        ]
        for row in good + wrong {
            let swiftOwns = TableRow.parse(row).contains { row in session.owned.contains { row.matches($0) } }
            let result = try simulate(session, restoring: true, env: ["TEST_ROWS":row])
            try check(swiftOwns == good.contains(row) && result.status == 0 &&
                      result.deletions.count == (swiftOwns ? 1 : 0), "ownership \(row)")
        }
        let restore = try simulate(session, restoring: true, env: ["TEST_ROWS":good.joined(separator: "\n")])
        try check(restore.status == 0 && restore.deletions == [
            "delete -host 10.91.2.70", "delete -net 10.40.16.0/20", "delete -net 192.168.0.0/16"
        ], "reverse recovery")
        var pending = session
        pending.pending = true
        let recovery = try simulate(pending, restoring: true, env: ["TEST_ROWS":good[0] + "\n" + wrong[0]])
        try check(recovery.status == 0 && recovery.deletions == ["delete -net 192.168.0.0/16"], "partial recovery")
        let failedRestore = try simulate(pending, restoring: true, actions: [order],
                                         env: ["TEST_ROWS":good[0], "TEST_FAILURE":blocks[0]])
        try check(failedRestore.status == 20 && !failedRestore.text.contains("setup <"), "delete failure")
        let absent = try simulate(pending, restoring: true)
        try check(absent.status == 0 && absent.deletions.isEmpty, "already removed")
        try check(Admin.recoveryNotes(pending, rows:TableRow.parse(wrong[0]), order:[]).count == 1, "unmarked route warning")
        try check(Admin.recoveryNotes(pending, rows:TableRow.parse(wrong[1]), order:[]).isEmpty, "ignore scoped routes")
        pending.order = Change(before:["Ethernet", "Wi-Fi"], after:["Wi-Fi", "Ethernet"])
        try check(Admin.recoveryNotes(pending, rows:[], order:["Ethernet","Wi-Fi"]).isEmpty, "original order")
        try check(Admin.recoveryNotes(pending, rows:[], order:["VPN","Wi-Fi","Ethernet"]).count == 1, "third-party change")
        var alternate = session
        alternate.samples[blocks[0]] = "192.168.1.1"
        let alternateCheck = try simulate(alternate)
        try check(alternateCheck.status == 0 && alternateCheck.text.contains("lookup 192.168.1.1\n") &&
                  !alternateCheck.text.contains("lookup 192.168.0.1\n"), "skip hotspot samples")
        var invalid = session
        invalid.owned[0] = RouteSpec(target: "0.0.0.0/0", gateway: gateway, device: "en0")
        try check((try? Admin.script(invalid, restoring: true, policy: [])) == nil, "invalid stored route")
        print("CommandTests passed \(count) checks using simulated network tools.")
    }
}
