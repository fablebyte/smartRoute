import Foundation

// Only synthetic results. This test never starts a URLSession.
@main
struct GitHubProbeTests {
    static func main() {
        var checks = 0
        func check(_ ok: Bool, _ line: UInt = #line) {
            precondition(ok, "GitHubProbeTests.swift 第 \(line) 行检查失败")
            checks += 1
        }
        func format(_ status: Int?, _ error: Error? = nil, proxy: Bool? = nil) -> GitHubProbe {
            GitHubProbe.result(status: status, error: error, proxy: proxy, elapsed: 1.234, phase: "TLS 握手")
        }
        let ok = format(200, proxy: true)
        check(ok.succeeded && ok.summary.contains("HTTP 200"))
        check(ok.detail.contains("经过代理") && ok.detail.contains("1.23"))
        check(format(204, proxy: false).detail.contains("未检测到代理"))
        check(format(200).detail.contains("未知"))
        check(!format(302).succeeded && format(302).summary.contains("重定向"))
        check(!format(403).succeeded && format(403).summary.contains("403"))
        check(!format(503).succeeded && format(503).summary.contains("503"))
        check(!format(nil).succeeded)
        let timeout = format(nil, URLError(.timedOut))
        check(!timeout.succeeded && timeout.summary == "TLS 握手超时")
        check(format(nil, URLError(.cannotFindHost)).summary.contains("DNS"))
        check(format(nil, URLError(.networkConnectionLost)).summary.contains("中断"))
        check(format(nil, URLError(.serverCertificateUntrusted)).summary.contains("TLS"))
        check(!format(200, URLError(.networkConnectionLost)).succeeded)
        let privateError = NSError(domain: "test", code: -1, userInfo: [NSLocalizedDescriptionKey: "private"])
        let failed = format(nil, privateError)
        check(!failed.succeeded && !failed.summary.contains("private") && !failed.detail.contains("private"))
        print("通过 \(checks) 项 GitHub 测试结果离线检查。")
    }
}
