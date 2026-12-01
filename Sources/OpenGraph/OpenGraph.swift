import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct OpenGraph {
    
    public let source: [OpenGraphMetadata: String]
    
    /// A session configuration with no cookie jar, URL cache, or credential store,
    /// so a preview never sends, receives, or replays state shared with the rest of the app.
    /// Start from this value when customizing the configuration passed to `fetch`.
    public static var isolatedSessionConfiguration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return configuration
    }
    
    /// Fetches `url` and parses its Open Graph metadata.
    ///
    /// The URL is usually chosen by someone else, so do not point this at a URL that should
    /// receive the app's session. The default configuration uses no shared cookie, cache, or
    /// credential storage; a configuration you pass is used as given, including any stores it references.
    @discardableResult
    public static func fetch(url: URL, headers: [String: String]? = nil, configuration: URLSessionConfiguration = isolatedSessionConfiguration, completion: @escaping (Result<OpenGraph, Error>) -> Void) -> URLSessionDataTask {
        var mutableURLRequest = URLRequest(url: url)
        headers?.compactMapValues { $0 }.forEach {
            mutableURLRequest.setValue($1, forHTTPHeaderField: $0)
        }
        let session = URLSession(configuration: configuration)
        let task = session.dataTask(with: mutableURLRequest, completionHandler: { data, response, error in
            if let error = error {
                completion(.failure(error))
            } else {
                handleFetchResult(data: data, response: response, completion: completion)
            }
        })
        task.resume()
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
