import Foundation

/// One user-initiated request. No proxy override, automatic retries by the app,
/// browser state, redirects, saved HTTP credentials or persistent session.
struct GitHubProbe: Sendable {
    let summary: String
    let detail: String
    let succeeded: Bool

    static func run() async -> Self {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 8
        config.waitsForConnectivity = false
        var request = URLRequest(url: URL(string: "https://github.com/")!)
        request.httpMethod = "HEAD"
        request.httpShouldHandleCookies = false
        return await withCheckedContinuation { completion in
            let delegate = Observer(completion)
            let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            session.dataTask(with: request).resume()
        }
    }

    // Foundation invokes these callbacks on the session's private serial queue.
    private final class Observer: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let completion: CheckedContinuation<GitHubProbe, Never>
        let start = ProcessInfo.processInfo.systemUptime
        var transaction: URLSessionTaskTransactionMetrics?
        init(_ completion: CheckedContinuation<GitHubProbe, Never>) { self.completion = completion }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            let trust = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
            completionHandler(trust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            urlSession(session, didReceive: challenge, completionHandler: completionHandler)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            transaction = metrics.transactionMetrics.last
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            session.finishTasksAndInvalidate()
            let status = (task.response as? HTTPURLResponse)?.statusCode
            let m = transaction
            let phase: String
            if m?.responseStartDate != nil { phase = "接收响应" }
            else if m?.requestEndDate != nil { phase = "等待首字节" }
            else if m?.requestStartDate != nil { phase = "发送请求" }
            else if m?.secureConnectionStartDate != nil && m?.secureConnectionEndDate == nil { phase = "TLS 握手" }
            else if m?.connectStartDate != nil && m?.connectEndDate == nil { phase = "建立连接" }
            else if m?.domainLookupStartDate != nil && m?.domainLookupEndDate == nil { phase = "DNS 解析" }
            else { phase = "网络请求" }
            completion.resume(returning: GitHubProbe.result(status: status, error: error,
                                                           proxy: m?.isProxyConnection, elapsed: elapsed, phase: phase))
        }
    }

    static func result(status: Int?, error: Error?, proxy: Bool?, elapsed: TimeInterval, phase: String) -> Self {
        let path = proxy.map { $0 ? "本次经过代理" : "本次未检测到代理" } ?? "代理路径未知"
        let duration = String(format: "%.2f 秒", elapsed)
        let detail = "\(path) · \(duration)"
        if let error {
            let message: String
            switch (error as? URLError)?.code {
            case .timedOut: message = phase + "超时"
            case .cannotFindHost, .dnsLookupFailed: message = "DNS 解析失败"
            case .cannotConnectToHost: message = "无法建立连接"
            case .networkConnectionLost: message = "连接中断"
            case .notConnectedToInternet: message = "网络不可用"
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid: message = "TLS 验证失败"
            case .userAuthenticationRequired, .userCancelledAuthentication: message = "需要身份验证"
            case .cancelled: message = "请求已取消"
            default: message = phase + "失败"
            }
            return Self(summary: message, detail: detail, succeeded: false)
        }
        guard let status else { return Self(summary: "未收到 HTTP 响应", detail: detail, succeeded: false) }
        let ok = (200...299).contains(status)
        let label = ok ? "访问成功" : (300...399).contains(status) ? "未跟随重定向" : "请求未成功"
        return Self(summary: "\(label) · HTTP \(status)", detail: detail, succeeded: ok)
    }
}
