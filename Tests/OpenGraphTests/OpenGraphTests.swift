import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Darwin)
import Darwin
#endif
@testable import OpenGraph

/// `OpenGraph.fetch` is the only operation that builds a URL session.
/// `OpenGraph.init(htmlString:)` and `OpenGraphParser.parse` only parse a string the caller already has.
final class OpenGraphTests: XCTestCase {
    override func setUp() {
        super.setUp()
        clearSharedURLSessionState()
    }

    override func tearDown() {
        clearSharedURLSessionState()
        super.tearDown()
    }

    func testDefaultFetchOmitsCookiesFromTheSharedJar() throws {
        let server = try PreviewCaptureServer { _ in
            Self.htmlResponse(title: "Live preview", setCookie: nil)
        }
        defer { server.stop() }
        let url = try server.url()
        let stored = try XCTUnwrap(HTTPCookie(properties: [
            .name: "app_session",
            .value: "placeholder-session",
            .domain: url.host ?? "127.0.0.1",
            .path: "/",
        ]))
        HTTPCookieStorage.shared.setCookie(stored)

        _ = try fetch(url)

        let raw = try XCTUnwrap(server.requests.first)
        XCTAssertFalse(
            raw.contains("app_session"),
            "A preview of a host already in the shared cookie jar sent that jar's cookie"
        )
        XCTAssertFalse(raw.contains("Cookie:"))
    }

    func testDefaultFetchDoesNotStoreResponseCookiesInTheSharedJar() throws {
        let server = try PreviewCaptureServer { _ in
            Self.htmlResponse(title: "Live preview", setCookie: "preview_jar=placeholder-from-response; Path=/")
        }
        defer { server.stop() }
        let url = try server.url()

        _ = try fetch(url)

        let stored = HTTPCookieStorage.shared.cookies(for: url) ?? []
        XCTAssertNil(stored.first { $0.name == "preview_jar" })
    }

    func testDefaultFetchDoesNotAnswerChallengesFromTheSharedCredentialStore() throws {
        let server = try PreviewCaptureServer { request in
            if request.contains("Authorization:") {
                return Self.htmlResponse(title: "Live preview", setCookie: nil)
            }
            return Self.basicChallengeResponse()
        }
        defer { server.stop() }
        let url = try server.url()
        let space = URLProtectionSpace(
            host: try XCTUnwrap(url.host),
            port: url.port ?? 80,
            protocol: url.scheme,
            realm: "preview",
            authenticationMethod: NSURLAuthenticationMethodHTTPBasic
        )
        let credential = URLCredential(user: "placeholder-user", password: "placeholder-secret", persistence: .forSession)
        URLCredentialStorage.shared.setDefaultCredential(credential, for: space)
        defer { URLCredentialStorage.shared.remove(credential, for: space) }

        _ = try? fetch(url)

        let sawAuthorization = server.requests.contains { $0.contains("Authorization:") }
        XCTAssertFalse(
            sawAuthorization,
            "A preview answered an authentication challenge with the shared credential store"
        )
    }

    func testDefaultFetchDoesNotReplayASharedCacheEntry() throws {
        let server = try PreviewCaptureServer { _ in
            Self.htmlResponse(title: "Live preview", setCookie: nil)
        }
        defer { server.stop() }
        let url = try server.url()
        let poisoned = Data("<html><head><meta property=\"og:title\" content=\"Poisoned\"></head></html>".utf8)
        let cachedResponse = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Type": "text/html; charset=utf-8",
                "Cache-Control": "public, max-age=3600",
            ]
        )
        let cached = CachedURLResponse(
            response: try XCTUnwrap(cachedResponse),
            data: poisoned,
            storagePolicy: .allowed
        )
        URLCache.shared.storeCachedResponse(cached, for: URLRequest(url: url))

        let graph = try fetch(url)

        XCTAssertEqual(graph[.title], "Live preview")
        XCTAssertEqual(server.requests.count, 1)
    }

    func testDefaultFetchDoesNotInsertTheResponseIntoTheSharedCache() throws {
        let server = try PreviewCaptureServer { _ in
            Self.htmlResponse(title: "Live preview", setCookie: nil)
        }
        defer { server.stop() }
        let url = try server.url()

        _ = try fetch(url)

        XCTAssertNil(URLCache.shared.cachedResponse(for: URLRequest(url: url)))
    }

    private func fetch(_ url: URL) throws -> OpenGraph {
        let finished = expectation(description: "fetch \(url.absoluteString)")
        var result: Result<OpenGraph, Error>?
        let task = OpenGraph.fetch(url: url) {
            result = $0
            finished.fulfill()
        }
        wait(for: [finished], timeout: 20)
        withExtendedLifetime(task) {}
        return try XCTUnwrap(result).get()
    }

    private static func htmlResponse(title: String, setCookie: String?) -> String {
        let body = "<html><head><meta property=\"og:title\" content=\"\(title)\"></head></html>"
        var header = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nCache-Control: public, max-age=3600\r\n"
        if let setCookie = setCookie {
            header += "Set-Cookie: \(setCookie)\r\n"
        }
        header += "Connection: close\r\n\r\n"
        return header + body
    }

    private static func basicChallengeResponse() -> String {
        "HTTP/1.1 401 Unauthorized\r\nWWW-Authenticate: Basic realm=\"preview\"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
    }

    private func clearSharedURLSessionState() {
        if let cookies = HTTPCookieStorage.shared.cookies {
            for cookie in cookies {
                HTTPCookieStorage.shared.deleteCookie(cookie)
            }
        }
        URLCache.shared.removeAllCachedResponses()
    }

    static var allTests = [
        ("testDefaultFetchOmitsCookiesFromTheSharedJar", testDefaultFetchOmitsCookiesFromTheSharedJar),
        ("testDefaultFetchDoesNotStoreResponseCookiesInTheSharedJar", testDefaultFetchDoesNotStoreResponseCookiesInTheSharedJar),
        ("testDefaultFetchDoesNotAnswerChallengesFromTheSharedCredentialStore", testDefaultFetchDoesNotAnswerChallengesFromTheSharedCredentialStore),
        ("testDefaultFetchDoesNotReplayASharedCacheEntry", testDefaultFetchDoesNotReplayASharedCacheEntry),
        ("testDefaultFetchDoesNotInsertTheResponseIntoTheSharedCache", testDefaultFetchDoesNotInsertTheResponseIntoTheSharedCache),
    ]
}

private final class PreviewCaptureServer {
    private let listenFD: Int32
    private let queue = DispatchQueue(label: "opengraph.preview-capture")
    private let stateLock = NSLock()
    private var storedRequests: [String] = []
    private var stopped = false
    private let responder: (String) -> String
    let port: UInt16

    var requests: [String] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return storedRequests
    }

    init(responder: @escaping (String) -> String) throws {
        self.responder = responder
        #if canImport(Darwin)
        let streamType: Int32 = SOCK_STREAM
        #else
        let streamType = Int32(SOCK_STREAM.rawValue)
        #endif
        listenFD = socket(AF_INET, streamType, 0)
        if listenFD < 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var yes: Int32 = 1
        setsockopt(listenFD, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout.size(ofValue: yes)))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let descriptor = listenFD
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if bound != 0 || listen(descriptor, 16) != 0 {
            close(descriptor)
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var boundAddress = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &boundAddress) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(descriptor, $0, &length)
            }
        }
        if named != 0 {
            close(listenFD)
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        port = UInt16(bigEndian: boundAddress.sin_port)
        queue.async { [weak self] in
            self?.acceptLoop()
        }
    }

    func url() throws -> URL {
        try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/preview"))
    }

    func stop() {
        stateLock.lock()
        stopped = true
        stateLock.unlock()
        #if canImport(Darwin)
        let shutdownHow: Int32 = SHUT_RDWR
        #else
        let shutdownHow = Int32(SHUT_RDWR)
        #endif
        shutdown(listenFD, shutdownHow)
        close(listenFD)
    }

    private func acceptLoop() {
        while true {
            stateLock.lock()
            let shouldStop = stopped
            stateLock.unlock()
            if shouldStop {
                return
            }
            let client = accept(listenFD, nil, nil)
            if client < 0 {
                return
            }
            handle(client)
        }
    }

    private func handle(_ client: Int32) {
        defer { close(client) }
        var buffer: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: 2048)
        while true {
            let count = read(client, &chunk, chunk.count)
            if count <= 0 {
                return
            }
            buffer.append(contentsOf: chunk.prefix(count))
            if buffer.contains(13), let text = String(bytes: buffer, encoding: .utf8), text.contains("\r\n\r\n") {
                stateLock.lock()
                storedRequests.append(text)
                stateLock.unlock()
                let response = responder(text)
                _ = response.withCString { pointer in
                    write(client, pointer, strlen(pointer))
                }
                return
            }
        }
    }
}
