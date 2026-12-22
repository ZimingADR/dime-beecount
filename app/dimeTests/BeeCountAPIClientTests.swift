//
//  BeeCountAPIClientTests.swift
//  dimeTests
//

@testable import dime
import XCTest

private final class MockTokenStore: TokenStoring {
    var accessToken: String?
    var refreshToken: String?
    var userEmail: String?
    var userId: String?
    var deviceId: String = "test-device-1"

    func clearSession() {
        accessToken = nil
        refreshToken = nil
        userEmail = nil
        userId = nil
    }
}

private final class MockURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    static var recordedRequests: [URLRequest] = []
    static let lock = NSLock()

    static func reset() {
        lock.lock()
        recordedRequests = []
        handler = nil
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.recordedRequests.append(request)
        let currentHandler = Self.handler
        Self.lock.unlock()

        guard let currentHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try currentHandler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class BeeCountAPIClientTests: XCTestCase {
    private var tokens: MockTokenStore!
    private var client: BeeCountAPIClient!

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
        tokens = MockTokenStore()
        tokens.accessToken = "old-access"
        tokens.refreshToken = "old-refresh"

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: cfg)
        client = BeeCountAPIClient(session: session, tokenStore: tokens, baseURLProvider: { "https://example.test" })
    }

    func testSingleFlightRefreshOnConcurrent401() async throws {
        var refreshCount = 0
        let countLock = NSLock()

        MockURLProtocol.handler = { request in
            let path = request.url?.path ?? ""
            let auth = request.value(forHTTPHeaderField: "Authorization")

            if path == "/api/v1/auth/refresh" {
                countLock.lock()
                refreshCount += 1
                countLock.unlock()
                let json = """
                {"user":{"id":"u1","email":"a@b.com"},"access_token":"new-access","refresh_token":"new-refresh","expires_in":3600,"device_id":"test-device-1"}
                """
                return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(json.utf8))
            }

            if auth == "Bearer old-access" {
                return (HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!, Data("{\"detail\":\"expired\"}".utf8))
            }

            let json = "[]"
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(json.utf8))
        }

        async let first = client.listLedgers()
        async let second = client.listLedgers()
        let results = try await (first, second)

        XCTAssertEqual(results.0.count, 0)
        XCTAssertEqual(results.1.count, 0)
        XCTAssertEqual(refreshCount, 1)
        XCTAssertEqual(tokens.accessToken, "new-access")
        XCTAssertEqual(tokens.refreshToken, "new-refresh")
    }

    func testPullUsesRestoreDeviceIdWhenRestoring() async throws {
        MockURLProtocol.handler = { request in
            let query = request.url?.query ?? ""
            XCTAssertTrue(query.contains("restore_device_id=test-device-1"))
            XCTAssertFalse(query.contains("&device_id="))
            let json = """
            {"changes":[],"server_cursor":42,"has_more":false}
            """
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(json.utf8))
        }

        let res = try await client.pullChanges(since: 0, limit: 1000, deviceId: "test-device-1", isRestore: true)
        XCTAssertEqual(res.server_cursor, 42)
        XCTAssertFalse(res.has_more)
    }

    func testMultipartAttachmentUploadContainsLedgerAndFile() async throws {
        MockURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/attachments/upload")
            let ct = request.value(forHTTPHeaderField: "Content-Type") ?? ""
            XCTAssertTrue(ct.contains("multipart/form-data"))
            let json = """
            {"file_id":"f-1","ledger_id":"l-1","sha256":"abc123","size":4,"mime_type":"image/jpeg","file_name":"photo.jpg","created_at":"2026-12-22T08:00:00Z"}
            """
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(json.utf8))
        }

        let res = try await client.uploadAttachment(ledgerId: "l-1", data: Data([1, 2, 3, 4]), fileName: "photo.jpg")
        XCTAssertEqual(res.file_id, "f-1")
        XCTAssertEqual(res.sha256, "abc123")
    }

    func testOutboxOrderingEnforcesDependencies() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("outbox-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }

        let outbox = SyncOutboxStore(fileURL: url)
        let now = Date()
        outbox.enqueue(kind: .transaction, syncId: "tx-1", action: .upsert, updatedAt: now)
        outbox.enqueue(kind: .budget, syncId: "bgt-1", action: .upsert, updatedAt: now)
        outbox.enqueue(kind: .category, syncId: "cat-1", action: .upsert, updatedAt: now)
        outbox.enqueue(kind: .account, syncId: "acc-1", action: .upsert, updatedAt: now)

        let ordered = outbox.allOrdered().map(\.kind)
        XCTAssertEqual(ordered, [.account, .category, .budget, .transaction])
    }
}
