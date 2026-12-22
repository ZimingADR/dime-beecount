//
//  BeeCountAPIClient.swift
//  dime
//
//  Clean-room URLSession actor client with single-flight JWT refresh
//  for BeeCount-Cloud v1.12.0 HTTP API.
//

import Foundation

enum BeeCountAPIError: Error, LocalizedError, Equatable {
    case invalidBaseURL
    case notAuthenticated
    case sessionExpired
    case twoFactorRequired
    case httpStatus(Int, String)
    case decodingFailed(String)
    case network(String)

    var errorDescription: String? {
        switch self {
        case .invalidBaseURL:
            return bcString("sync.error.invalidURL")
        case .notAuthenticated:
            return bcString("sync.error.notLoggedIn")
        case .sessionExpired:
            return bcString("sync.error.sessionExpired")
        case .twoFactorRequired:
            return bcString("sync.error.2faRequired")
        case let .httpStatus(code, message):
            return bcFormat("sync.error.server", code, message)
        case let .decodingFailed(message):
            return message
        case let .network(message):
            return bcFormat("sync.error.network", message)
        }
    }
}

actor BeeCountAPIClient {
    private let session: URLSession
    private let tokenStore: TokenStoring
    private var baseURLProvider: () -> String
    private var refreshTask: Task<String, Error>?

    init(
        session: URLSession = .shared,
        tokenStore: TokenStoring = KeychainTokenStore.shared,
        baseURLProvider: @escaping () -> String = { BeeCountSyncConfig.shared.baseURL }
    ) {
        self.session = session
        self.tokenStore = tokenStore
        self.baseURLProvider = baseURLProvider
    }

    // MARK: - Auth

    func login(
        baseURL: String,
        email: String,
        password: String,
        deviceName: String,
        appVersion: String,
        osVersion: String,
        deviceModel: String
    ) async throws -> AuthLoginResponse {
        guard let root = BeeCountSyncConfig.validatedBaseURL(baseURL) else {
            throw BeeCountAPIError.invalidBaseURL
        }
        let payload = AuthLoginRequest(
            email: email.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password,
            device_id: tokenStore.deviceId,
            device_name: deviceName,
            platform: "ios",
            app_version: appVersion,
            os_version: osVersion,
            device_model: deviceModel,
            client_type: "app"
        )
        let response: AuthLoginResponse = try await sendJSON(
            baseURL: root,
            path: "/api/v1/auth/login",
            method: "POST",
            body: payload,
            authorized: false,
            allowRefresh: false
        )
        if response.requires_2fa != true,
           let access = response.access_token,
           let refresh = response.refresh_token {
            tokenStore.accessToken = access
            tokenStore.refreshToken = refresh
            tokenStore.userEmail = response.user?.email ?? email
            tokenStore.userId = response.user?.id
        }
        return response
    }

    func verify2FA(
        baseURL: String,
        challengeToken: String,
        method: String,
        code: String,
        deviceName: String
    ) async throws -> AuthLoginResponse {
        guard let root = BeeCountSyncConfig.validatedBaseURL(baseURL) else {
            throw BeeCountAPIError.invalidBaseURL
        }
        let payload = TwoFAVerifyRequest(
            challenge_token: challengeToken,
            method: method,
            code: code.trimmingCharacters(in: .whitespacesAndNewlines),
            device_id: tokenStore.deviceId,
            device_name: deviceName,
            platform: "ios",
            client_type: "app"
        )
        let response: AuthLoginResponse = try await sendJSON(
            baseURL: root,
            path: "/api/v1/auth/2fa/verify",
            method: "POST",
            body: payload,
            authorized: false,
            allowRefresh: false
        )
        if let access = response.access_token, let refresh = response.refresh_token {
            tokenStore.accessToken = access
            tokenStore.refreshToken = refresh
            tokenStore.userEmail = response.user?.email
            tokenStore.userId = response.user?.id
        }
        return response
    }

    func logout() async {
        defer { tokenStore.clearSession() }
        guard let root = BeeCountSyncConfig.validatedBaseURL(baseURLProvider()) else { return }
        let body = AuthLogoutRequest(refresh_token: tokenStore.refreshToken)
        let _ = try? await sendRaw(
            baseURL: root,
            path: "/api/v1/auth/logout",
            method: "POST",
            bodyData: JSONEncoder().encode(body),
            contentType: "application/json",
            authorized: true,
            allowRefresh: false
        )
    }

    /// Single-flight token refresh so concurrent 401 responses share one refresh request.
    func refreshAccessToken() async throws -> String {
        if let existing = refreshTask {
            return try await existing.value
        }

        let task = Task<String, Error> {
            guard let root = BeeCountSyncConfig.validatedBaseURL(baseURLProvider()) else {
                throw BeeCountAPIError.invalidBaseURL
            }
            guard let refresh = tokenStore.refreshToken, !refresh.isEmpty else {
                tokenStore.clearSession()
                throw BeeCountAPIError.sessionExpired
            }
            let payload = AuthRefreshRequest(refresh_token: refresh)
            do {
                let response: AuthTokenResponse = try await sendJSON(
                    baseURL: root,
                    path: "/api/v1/auth/refresh",
                    method: "POST",
                    body: payload,
                    authorized: false,
                    allowRefresh: false
                )
                tokenStore.accessToken = response.access_token
                tokenStore.refreshToken = response.refresh_token
                tokenStore.userEmail = response.user.email
                tokenStore.userId = response.user.id
                return response.access_token
            } catch BeeCountAPIError.httpStatus(let code, _) where code == 401 || code == 403 {
                tokenStore.clearSession()
                throw BeeCountAPIError.sessionExpired
            }
        }

        refreshTask = task
        defer { refreshTask = nil }
        return try await task.value
    }

    // MARK: - Sync Endpoints

    func listLedgers() async throws -> [SyncLedgerOut] {
        let root = try currentBaseURL()
        return try await sendJSON(
            baseURL: root,
            path: "/api/v1/sync/ledgers",
            method: "GET",
            body: Optional<String>.none,
            authorized: true,
            allowRefresh: true
        )
    }

    func pushChanges(deviceId: String, changes: [SyncChangeIn]) async throws -> SyncPushResponse {
        let root = try currentBaseURL()
        let request = SyncPushRequest(return_results: true, device_id: deviceId, changes: changes)
        return try await sendJSON(
            baseURL: root,
            path: "/api/v1/sync/push",
            method: "POST",
            body: request,
            authorized: true,
            allowRefresh: true
        )
    }

    func pullChanges(since: Int64, limit: Int = 1000, deviceId: String, isRestore: Bool) async throws -> SyncPullResponse {
        let root = try currentBaseURL()
        var query = [
            URLQueryItem(name: "since", value: String(since)),
            URLQueryItem(name: "limit", value: String(limit))
        ]
        // API contract: send restore_device_id INSTEAD OF device_id when rebuilding/restoring.
        if isRestore {
            query.append(URLQueryItem(name: "restore_device_id", value: deviceId))
        } else {
            query.append(URLQueryItem(name: "device_id", value: deviceId))
        }
        return try await sendJSON(
            baseURL: root,
            path: "/api/v1/sync/pull",
            queryItems: query,
            method: "GET",
            body: Optional<String>.none,
            authorized: true,
            allowRefresh: true
        )
    }

    // MARK: - Attachment Endpoints

    func batchExistsAttachments(ledgerId: String, sha256List: [String]) async throws -> [AttachmentExistsItem] {
        guard !sha256List.isEmpty else { return [] }
        let root = try currentBaseURL()
        let body = AttachmentBatchExistsRequest(ledger_id: ledgerId, sha256_list: sha256List)
        let response: AttachmentBatchExistsResponse = try await sendJSON(
            baseURL: root,
            path: "/api/v1/attachments/batch-exists",
            method: "POST",
            body: body,
            authorized: true,
            allowRefresh: true
        )
        return response.items ?? []
    }

    func uploadAttachment(
        ledgerId: String,
        data: Data,
        fileName: String,
        mimeType: String = "image/jpeg"
    ) async throws -> AttachmentUploadOut {
        let root = try currentBaseURL()
        let boundary = "Boundary-\(UUID().uuidString)"
        let multipart = Self.makeMultipartBody(
            boundary: boundary,
            fields: ["ledger_id": ledgerId],
            fileFieldName: "file",
            fileName: fileName,
            mimeType: mimeType,
            fileData: data
        )
        let raw = try await sendRaw(
            baseURL: root,
            path: "/api/v1/attachments/upload",
            method: "POST",
            bodyData: multipart,
            contentType: "multipart/form-data; boundary=\(boundary)",
            authorized: true,
            allowRefresh: true
        )
        do {
            return try JSONDecoder().decode(AttachmentUploadOut.self, from: raw)
        } catch {
            throw BeeCountAPIError.decodingFailed(error.localizedDescription)
        }
    }

    func downloadAttachment(fileId: String, thumbnail: Bool) async throws -> Data {
        let root = try currentBaseURL()
        let encoded = fileId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? fileId
        let path = thumbnail ? "/api/v1/attachments/\(encoded)/thumbnail" : "/api/v1/attachments/\(encoded)"
        return try await sendRaw(
            baseURL: root,
            path: path,
            method: "GET",
            bodyData: nil,
            contentType: nil,
            authorized: true,
            allowRefresh: true
        )
    }

    // MARK: - Core Transport

    private func currentBaseURL() throws -> URL {
        guard let url = BeeCountSyncConfig.validatedBaseURL(baseURLProvider()) else {
            throw BeeCountAPIError.invalidBaseURL
        }
        return url
    }

    private func sendJSON<Body: Encodable, Response: Decodable>(
        baseURL: URL,
        path: String,
        queryItems: [URLQueryItem]? = nil,
        method: String,
        body: Body?,
        authorized: Bool,
        allowRefresh: Bool
    ) async throws -> Response {
        let bodyData = try body.map { try JSONEncoder().encode($0) }
        let raw = try await sendRaw(
            baseURL: baseURL,
            path: path,
            queryItems: queryItems,
            method: method,
            bodyData: bodyData,
            contentType: bodyData == nil ? nil : "application/json",
            authorized: authorized,
            allowRefresh: allowRefresh
        )
        do {
            return try JSONDecoder().decode(Response.self, from: raw)
        } catch {
            throw BeeCountAPIError.decodingFailed(error.localizedDescription)
        }
    }

    private func sendRaw(
        baseURL: URL,
        path: String,
        queryItems: [URLQueryItem]? = nil,
        method: String,
        bodyData: Data?,
        contentType: String?,
        authorized: Bool,
        allowRefresh: Bool
    ) async throws -> Data {
        var components = URLComponents(url: baseURL.appendingPathComponent(path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))), resolvingAgainstBaseURL: false)
        if let queryItems, !queryItems.isEmpty {
            components?.queryItems = queryItems
        }
        guard let url = components?.url else {
            throw BeeCountAPIError.invalidBaseURL
        }

        var request = URLRequest(url: url, timeoutInterval: 45)
        request.httpMethod = method
        request.httpBody = bodyData
        if let contentType {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        if authorized {
            guard let token = tokenStore.accessToken, !token.isEmpty else {
                throw BeeCountAPIError.notAuthenticated
            }
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw BeeCountAPIError.network(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw BeeCountAPIError.network("Invalid HTTP response")
        }

        if http.statusCode == 401 && authorized && allowRefresh {
            let newToken = try await refreshAccessToken()
            var retry = request
            retry.setValue("Bearer \(newToken)", forHTTPHeaderField: "Authorization")
            let retryData: Data
            let retryResp: URLResponse
            do {
                (retryData, retryResp) = try await session.data(for: retry)
            } catch {
                throw BeeCountAPIError.network(error.localizedDescription)
            }
            guard let retryHTTP = retryResp as? HTTPURLResponse else {
                throw BeeCountAPIError.network("Invalid HTTP response")
            }
            if (200..<300).contains(retryHTTP.statusCode) {
                return retryData
            }
            throw BeeCountAPIError.httpStatus(retryHTTP.statusCode, Self.errorMessage(from: retryData))
        }

        guard (200..<300).contains(http.statusCode) else {
            throw BeeCountAPIError.httpStatus(http.statusCode, Self.errorMessage(from: data))
        }

        return data
    }

    static func makeMultipartBody(
        boundary: String,
        fields: [String: String],
        fileFieldName: String,
        fileName: String,
        mimeType: String,
        fileData: Data
    ) -> Data {
        var body = Data()
        let lineBreak = "\r\n"

        for (key, value) in fields.sorted(by: { $0.key < $1.key }) {
            body.append(Data("--\(boundary)\(lineBreak)".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"\(key)\"\(lineBreak)\(lineBreak)".utf8))
            body.append(Data("\(value)\(lineBreak)".utf8))
        }

        body.append(Data("--\(boundary)\(lineBreak)".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"\(fileFieldName)\"; filename=\"\(fileName)\"\(lineBreak)".utf8))
        body.append(Data("Content-Type: \(mimeType)\(lineBreak)\(lineBreak)".utf8))
        body.append(fileData)
        body.append(Data("\(lineBreak)--\(boundary)--\(lineBreak)".utf8))

        return body
    }

    private static func errorMessage(from data: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let detail = json["detail"] as? String, !detail.isEmpty {
                return detail
            }
            if let message = json["message"] as? String, !message.isEmpty {
                return message
            }
        }
        let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? "Request failed" : String(text.prefix(180))
    }
}
