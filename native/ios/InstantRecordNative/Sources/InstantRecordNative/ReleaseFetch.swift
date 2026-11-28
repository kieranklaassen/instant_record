import Foundation

/// Fetches what a release is made of. A server that answered in any way throws
/// Releases.Trouble, and one that did not throws what URLSession says: only the
/// second may be a phone with no network.
enum ReleaseFetch {
    /// Lists are small. A server may not send one for ever, nor one that fills the phone.
    static let mostList = 4_000_000

    private static func session(_ seconds: TimeInterval) -> URLSession {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForResource = seconds
        return URLSession(configuration: configuration)
    }
    private static let lists = session(30)
    private static let files = session(1800)

    @Sendable static func get(_ url: URL) async throws -> Data {
        let list = url.pathExtension == "json"
        // A copy kept on the way would hide what is new.
        let request = URLRequest(url: url, cachePolicy: list ? .reloadIgnoringLocalAndRemoteCacheData : .useProtocolCachePolicy)
        let task = (list ? lists : files).dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { done in
                task.delegate = Watch(most: list ? mostList : Releases.most, done)
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    // What URLSession says of an answer it could not use.
    private static let answers: Set<URLError.Code> = [.badServerResponse, .cannotParseResponse, .cannotDecodeRawData, .cannotDecodeContentData, .httpTooManyRedirects,
                                                      .redirectToNonExistentLocation, .dataLengthExceedsMaximum, .zeroByteResource, .userAuthenticationRequired, .unsupportedURL, .badURL]

    private final class Watch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let most: Int
        private let done: CheckedContinuation<Data, Error>
        private var data = Data(), answered = false, tooMuch = false

        init(most: Int, _ done: CheckedContinuation<Data, Error>) {
            self.most = most
            self.done = done
        }

        // A redirect is an answer too, wherever it leads.
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            answered = true
            completionHandler(request)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive more: Data) {
            answered = true
            data.append(more)
            if data.count > most {
                tooMuch = true
                dataTask.cancel()
            }
        }

        // One that hung up early may have answered and not be said to have.
        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            if metrics.transactionMetrics.contains(where: { $0.responseStartDate != nil }) { answered = true }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if tooMuch { return done.resume(throwing: Releases.Trouble.tooLarge) }
            guard let error else {
                guard (task.response as? HTTPURLResponse)?.statusCode == 200 else { return done.resume(throwing: Releases.Trouble.unreachable) }
                return done.resume(returning: data)
            }
            let code = (error as? URLError)?.code
            let said = code != .cancelled && (answered || task.response != nil || code.map(ReleaseFetch.answers.contains) == true)
            done.resume(throwing: said ? Releases.Trouble.unreachable : error)
        }
    }
}
