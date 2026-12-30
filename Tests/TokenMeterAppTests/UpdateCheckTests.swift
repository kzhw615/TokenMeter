#if os(macOS)
import XCTest
@testable import TokenMeterApp

final class UpdateCheckTests: XCTestCase {
    private final class Stub: URLProtocol {
        static let lock = NSLock()
        static var hits: [String] = []

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let url = request.url!
            Self.lock.withLock { Self.hits.append(url.host!) }
            let api = url.host == "api.github.com"
            let page = URL(string: "https://github.com/example/repo/releases/tag/v9999.0.0")!
            let response = HTTPURLResponse(url: api ? url : page, statusCode: api ? 403 : 200,
                                           httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    @MainActor func testConcurrentChecksShareOneRequestAndFallback() async throws {
        guard ProcessInfo.processInfo.environment["TM_TEST_HOME"] != nil else {
            throw XCTSkip("Use Scripts/test_isolated.py for a temporary preferences domain")
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Stub.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        Stub.lock.withLock { Stub.hits = [] }
        let model = AppModel(startServices: false)
        func finish() async throws {
            for _ in 0..<200 where model.updateChecking { try await Task.sleep(nanoseconds: 10_000_000) }
            XCTAssertFalse(model.updateChecking)
        }
        model.checkForUpdates(force: true, session: session)
        model.checkForUpdates(force: true, session: session)
        XCTAssertTrue(model.updateChecking)
        try await finish()
        let chain = ["api.github.com", "github.com"]
        XCTAssertEqual(Stub.lock.withLock { Stub.hits }, chain)
        XCTAssertEqual(model.latestVersion, "9999.0.0")
        XCTAssertEqual(model.releaseURL?.lastPathComponent, "v9999.0.0")
        model.checkForUpdates(force: true, session: session)
        try await finish()
        XCTAssertEqual(Stub.lock.withLock { Stub.hits }, chain + chain)
    }
}
#endif
