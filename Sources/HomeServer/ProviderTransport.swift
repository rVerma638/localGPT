import Foundation

/// Sends one request and hands back the reply as it arrives. No cookies, cache, retries or redirects,
/// so a key only ever reaches the address the admin saved.
enum ProviderTransport {
    /// Call `cancel` when done with the body, so a reply that is no longer wanted stops arriving.
    typealias Reply = (status: Int, wait: Int?, body: AsyncThrowingStream<Data, Error>, cancel: @Sendable () -> Void)

    /// Opens a request and fails unless the provider took it.
    static func accepted(_ request: URLRequest) async throws -> Reply {
        let reply = try await open(request)
        guard reply.status != 200 else { return reply }
        defer { reply.cancel() }
        var body = Data()
        do {
            for try await chunk in reply.body {
                body.append(chunk)
                if body.count > 65_536 { break }
            }
        } catch { /* The status still says what went wrong. */ }
        throw ProviderFailure(status: reply.status, body: body, wait: reply.wait)
    }

    private static func open(_ request: URLRequest) async throws -> Reply {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        // A thinking model can stay silent for a while before its first word.
        configuration.timeoutIntervalForRequest = 180
        configuration.timeoutIntervalForResource = 900
        let receiver = Receiver()
        let session = URLSession(configuration: configuration, delegate: receiver, delegateQueue: nil)
        let task = session.dataTask(with: request)
        defer { session.finishTasksAndInvalidate() }
        return try await withTaskCancellationHandler {
            try await receiver.start(task)
        } onCancel: { task.cancel() }
    }

    /// Reads a short reply in full.
    static func fetch(_ request: URLRequest, limit: Int = 8 * 1024 * 1024) async throws -> Data {
        let (_, _, body, cancel) = try await accepted(request)
        defer { cancel() }
        var data = Data()
        for try await chunk in body {
            data.append(chunk)
            guard data.count <= limit else { throw ProviderFailure.format }
        }
        return data
    }

    final class Receiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: CheckedContinuation<Reply, Error>?
        private let body: AsyncThrowingStream<Data, Error>
        private let output: AsyncThrowingStream<Data, Error>.Continuation

        override init() {
            (body, output) = AsyncThrowingStream.makeStream()
        }

        func start(_ task: URLSessionDataTask) async throws -> Reply {
            output.onTermination = { _ in task.cancel() }
            return try await withCheckedThrowingContinuation { continuation in
                lock.withLock { waiting = continuation }
                task.resume()
            }
        }

        /// Only errors that come before a request can be delivered count as not connected. After a timeout or a lost
        /// connection, the provider may have the request and may charge for it.
        static func failure(_ error: Error?) -> ProviderFailure {
            let before: Set<URLError.Code> = [.badURL, .unsupportedURL, .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost,
                                              .notConnectedToInternet, .secureConnectionFailed, .serverCertificateUntrusted,
                                              .serverCertificateHasBadDate, .serverCertificateNotYetValid,
                                              .serverCertificateHasUnknownRoot, .clientCertificateRejected]
            guard let code = (error as? URLError)?.code, before.contains(code) else { return .interrupted }
            return .connection
        }

        private func takeWaiting() -> CheckedContinuation<Reply, Error>? {
            lock.withLock {
                defer { waiting = nil }
                return waiting
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let wait = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init)
            takeWaiting()?.resume(returning: (status, wait.map { min(max($0, 1), 86_400) }, body, { dataTask.cancel() }))
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            output.yield(data)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            // The underlying error can name the full address, so it stops here.
            takeWaiting()?.resume(throwing: Self.failure(error))
            output.finish(throwing: error == nil ? nil : ProviderFailure.interrupted)
        }
    }
}
