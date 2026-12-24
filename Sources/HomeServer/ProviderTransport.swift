import Foundation

/// Sends one request and hands back the reply as it arrives. No cookies, cache, retries or redirects,
/// so a key only ever reaches the address the admin saved.
enum ProviderTransport {
    /// Call `cancel` when done with the body, so a reply that is no longer wanted stops arriving.
    typealias Reply = (status: Int, body: AsyncThrowingStream<Data, Error>, cancel: @Sendable () -> Void)

    static func open(_ request: URLRequest) async throws -> Reply {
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
        let (status, body, cancel) = try await open(request)
        defer { cancel() }
        guard status == 200 else { throw ProviderFailure(status: status) }
        var data = Data()
        for try await chunk in body {
            data.append(chunk)
            guard data.count <= limit else { throw ProviderFailure.format }
        }
        return data
    }

    private final class Receiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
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
            takeWaiting()?.resume(returning: (status, body, { dataTask.cancel() }))
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            output.yield(data)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            // The underlying error can name the full address, so it stops here.
            takeWaiting()?.resume(throwing: ProviderFailure.connection)
            output.finish(throwing: error == nil ? nil : ProviderFailure.interrupted)
        }
    }
}
