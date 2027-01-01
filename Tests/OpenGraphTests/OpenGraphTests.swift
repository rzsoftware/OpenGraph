import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import OpenGraph

final class OpenGraphTests: XCTestCase {
    private let url = URL(string: "https://example.com/preview")!

    func testExample() {
        // This is an example of a functional test case.
        // Use XCTAssert and related functions to verify your tests produce the correct
        // results.
    }

    func testFetchReadsTitleFromPreviewDocument() {
        StubURLProtocol.body = .complete(Data("<html><head><meta property=\"og:title\" content=\"Preview title\"></head></html>".utf8))
        let finished = expectation(description: "fetch finished")
        var graph: OpenGraph?
        OpenGraph.fetch(url: url, configuration: stubConfiguration()) { result in
            graph = try? result.get()
            finished.fulfill()
        }

        wait(for: [finished], timeout: 5)
        XCTAssertEqual(graph?[.title], "Preview title")
    }

    func testFetchTimesOutWhenBodyKeepsTrickling() {
        StubURLProtocol.body = .trickle(Data("<!-- more -->".utf8))
        let finished = expectation(description: "fetch finished")
        var error: Error?
        let task = OpenGraph.fetch(url: url, configuration: stubConfiguration(), timeout: 1) { result in
            if case .failure(let failure) = result {
                error = failure
            }
            finished.fulfill()
        }

        wait(for: [finished], timeout: 10)
        XCTAssertEqual((error as? URLError)?.code, .timedOut)
        XCTAssertGreaterThan(StubURLProtocol.chunksSent, 1)
        XCTAssertNotEqual(task.state, .running)
    }

    func testFetchTimeoutOverridesLongSessionTimeouts() {
        StubURLProtocol.body = .trickle(Data("<!-- more -->".utf8))
        let configuration = stubConfiguration()
        configuration.timeoutIntervalForRequest = 600
        configuration.timeoutIntervalForResource = 600
        let finished = expectation(description: "fetch finished")
        var error: Error?
        OpenGraph.fetch(url: url, configuration: configuration, timeout: 1) { result in
            if case .failure(let failure) = result {
                error = failure
            }
            finished.fulfill()
        }

        wait(for: [finished], timeout: 10)
        XCTAssertEqual((error as? URLError)?.code, .timedOut)
        XCTAssertEqual(StubURLProtocol.lastRequest?.timeoutInterval, 1)
        XCTAssertEqual(configuration.timeoutIntervalForResource, 600)
    }

    func testCancelledFetchReportsCancellationOnce() {
        StubURLProtocol.body = .trickle(Data("<!-- more -->".utf8))
        let finished = expectation(description: "fetch finished")
        var results: [Result<OpenGraph, Error>] = []
        let task = OpenGraph.fetch(url: url, configuration: stubConfiguration(), timeout: 1) { result in
            results.append(result)
            finished.fulfill()
        }
        task.cancel()

        wait(for: [finished], timeout: 5)
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertEqual(results.count, 1)
        if case .failure(let error)? = results.first {
            XCTAssertEqual((error as? URLError)?.code, .cancelled)
        } else {
            XCTFail("expected a cancellation error")
        }
    }

    private func stubConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return configuration
    }

    static var allTests = [
        ("testExample", testExample),
        ("testFetchReadsTitleFromPreviewDocument", testFetchReadsTitleFromPreviewDocument),
        ("testFetchTimesOutWhenBodyKeepsTrickling", testFetchTimesOutWhenBodyKeepsTrickling),
        ("testFetchTimeoutOverridesLongSessionTimeouts", testFetchTimeoutOverridesLongSessionTimeouts),
        ("testCancelledFetchReportsCancellationOnce", testCancelledFetchReportsCancellationOnce),
    ]
}

/// Serves either a whole HTML document or a body that keeps arriving and never finishes.
private final class StubURLProtocol: URLProtocol {
    enum Body {
        case complete(Data)
        case trickle(Data)
    }

    static var body: Body = .complete(Data())
    private static let lock = NSLock()
    private static var _chunksSent = 0
    private static var _lastRequest: URLRequest?

    static var chunksSent: Int {
        lock.lock()
        defer { lock.unlock() }
        return _chunksSent
    }

    static var lastRequest: URLRequest? {
        lock.lock()
        defer { lock.unlock() }
        return _lastRequest
    }

    private var timer: DispatchSourceTimer?

    override class func canInit(with request: URLRequest) -> Bool {
        return true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        return request
    }

    override func startLoading() {
        StubURLProtocol.lock.lock()
        StubURLProtocol._chunksSent = 0
        StubURLProtocol._lastRequest = request
        StubURLProtocol.lock.unlock()

        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/html; charset=utf-8"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        switch StubURLProtocol.body {
        case .complete(let data):
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        case .trickle(let chunk):
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "stub-url-protocol"))
            timer.schedule(deadline: .now(), repeating: 0.2)
            timer.setEventHandler { [weak self] in
                guard let self = self else { return }
                StubURLProtocol.lock.lock()
                StubURLProtocol._chunksSent += 1
                StubURLProtocol.lock.unlock()
                self.client?.urlProtocol(self, didLoad: chunk)
            }
            self.timer = timer
            timer.resume()
        }
    }

    override func stopLoading() {
        timer?.cancel()
        timer = nil
    }
}
