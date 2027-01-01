import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct OpenGraph {
    
    public static let defaultTimeout: TimeInterval = 15
    
    public let source: [OpenGraphMetadata: String]
    
    /// The completion handler runs exactly once. If the response has not finished within `timeout`
    /// seconds, the task is cancelled and the completion receives `URLError(.timedOut)`.
    @discardableResult
    public static func fetch(url: URL, headers: [String: String]? = nil, configuration: URLSessionConfiguration = .default, timeout: TimeInterval = OpenGraph.defaultTimeout, completion: @escaping (Result<OpenGraph, Error>) -> Void) -> URLSessionDataTask {
        var mutableURLRequest = URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: timeout)
        headers?.compactMapValues { $0 }.forEach {
            mutableURLRequest.setValue($1, forHTTPHeaderField: $0)
        }
        let sessionConfiguration = configuration.copy() as! URLSessionConfiguration
        sessionConfiguration.timeoutIntervalForRequest = min(sessionConfiguration.timeoutIntervalForRequest, timeout)
        sessionConfiguration.timeoutIntervalForResource = min(sessionConfiguration.timeoutIntervalForResource, timeout)
        let session = URLSession(configuration: sessionConfiguration)
        let gate = CompletionGate(completion)
        let task = session.dataTask(with: mutableURLRequest, completionHandler: { data, response, error in
            gate.cancelDeadline()
            if let error = error {
                gate.complete(.failure(error))
            } else {
                handleFetchResult(data: data, response: response, completion: gate.complete)
            }
        })
        // The request timeout is an idle timer that every received byte resets, and
        // swift-corelibs-foundation never enforces timeoutIntervalForResource, so the
        // overall deadline has to be enforced here.
        gate.startDeadline(after: timeout) { [weak task] in
            gate.complete(.failure(URLError(.timedOut)))
            task?.cancel()
        }
        task.resume()
        session.finishTasksAndInvalidate()
        return task
    }
    
    private static func handleFetchResult(data: Data?, response: URLResponse?, completion: @escaping (Result<OpenGraph, Error>) -> Void) {
        guard let data = data, let response = response as? HTTPURLResponse else {
            return
        }
        if !(200..<300).contains(response.statusCode) {
            completion(.failure(OpenGraphResponseError.unexpectedStatusCode(response.statusCode)))
        } else {
            guard let htmlString = String(data: data, encoding: String.Encoding.utf8) else {
                completion(.failure(OpenGraphParseError.encodingError))
                return
            }
            let og = OpenGraph(htmlString: htmlString)
            completion(.success(og))
        }
    }
    
    init(htmlString: String, injector: () -> OpenGraphParser = { DefaultOpenGraphParser() }) {
        let parser = injector()
        source = parser.parse(htmlString: htmlString)
    }
    
    public subscript (attributeName: OpenGraphMetadata) -> String? {
        return source[attributeName]
    }
}

private struct DefaultOpenGraphParser: OpenGraphParser {
}

private final class CompletionGate {
    private let lock = NSLock()
    private var completion: ((Result<OpenGraph, Error>) -> Void)?
    private var deadline: DispatchWorkItem?
    
    init(_ completion: @escaping (Result<OpenGraph, Error>) -> Void) {
        self.completion = completion
    }
    
    func startDeadline(after timeout: TimeInterval, onExpiry: @escaping () -> Void) {
        let workItem = DispatchWorkItem {
            self.cancelDeadline()
            onExpiry()
        }
        lock.lock()
        deadline = workItem
        lock.unlock()
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: workItem)
    }
    
    func cancelDeadline() {
        lock.lock()
        let pending = deadline
        deadline = nil
        lock.unlock()
        pending?.cancel()
    }
    
    func complete(_ result: Result<OpenGraph, Error>) {
        lock.lock()
        let pending = completion
        completion = nil
        lock.unlock()
        pending?(result)
    }
}
