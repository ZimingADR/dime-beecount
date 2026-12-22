//
//  BeeCountDTOs.swift
//  dime
//
//  Clean-room Swift Codable models for the BeeCount-Cloud v1.12.0 HTTP API.
//

import Foundation

// MARK: - Date Formatting & Parsing

enum BeeCountDateCodec {
    private static let isoWithFractional: ISO8601DateFormatter = {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        return fmt
    }()

    private static let isoStandard: ISO8601DateFormatter = {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime]
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        return fmt
    }()

    private static let sqliteFractional: DateFormatter = {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSS"
        return fmt
    }()

    private static let sqliteSeconds: DateFormatter = {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return fmt
    }()

    static func format(_ date: Date) -> String {
        isoStandard.string(from: date)
    }

    static func parse(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        if let date = isoWithFractional.date(from: raw) { return date }
        if let date = isoStandard.date(from: raw) { return date }
        if let date = sqliteFractional.date(from: raw) { return date }
        if let date = sqliteSeconds.date(from: raw) { return date }
        // Handle SQLite strings with arbitrary fractional precision (e.g. 3 or 6 digits).
        if raw.contains(" "), let dot = raw.firstIndex(of: ".") {
            let prefix = String(raw[..<dot])
            if let base = sqliteSeconds.date(from: prefix) {
                let fracStr = String(raw[raw.index(after: dot)...].prefix(6))
                if let frac = Double("0." + fracStr) {
                    return base.addingTimeInterval(frac)
                }
                return base
            }
        }
        return nil
    }
}

// MARK: - Dynamic JSON Value

enum JSONValue: Codable, Equatable {
    case string(String)
    case int(Int64)
    case double(Double)
    case bool(Bool)
    case array([JSONValue])
    case object([String: JSONValue])
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let bool = try? container.decode(Bool.self) {
            self = .bool(bool)
        } else if let int = try? container.decode(Int64.self) {
            self = .int(int)
        } else if let double = try? container.decode(Double.self) {
            self = .double(double)
        } else if let string = try? container.decode(String.self) {
            self = .string(string)
        } else if let array = try? container.decode([JSONValue].self) {
            self = .array(array)
        } else if let object = try? container.decode([String: JSONValue].self) {
            self = .object(object)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let v): try container.encode(v)
        case .int(let v): try container.encode(v)
        case .double(let v): try container.encode(v)
        case .bool(let v): try container.encode(v)
        case .array(let v): try container.encode(v)
        case .object(let v): try container.encode(v)
        case .null: try container.encodeNil()
        }
    }

    var stringValue: String? {
        if case .string(let v) = self { return v }
        return nil
    }

    var doubleValue: Double? {
        switch self {
        case .double(let v): return v
        case .int(let v): return Double(v)
        case .string(let s): return Double(s)
        default: return nil
        }
    }

    var intValue: Int? {
        switch self {
        case .int(let v): return Int(v)
        case .double(let v): return Int(v)
        case .string(let s): return Int(s)
        default: return nil
        }
    }

    var boolValue: Bool? {
        if case .bool(let v) = self { return v }
        return nil
    }

    var arrayValue: [JSONValue]? {
        if case .array(let v) = self { return v }
        return nil
    }

    var objectValue: [String: JSONValue]? {
        if case .object(let v) = self { return v }
        return nil
    }

    static func fromEncodable<T: Encodable>(_ value: T) throws -> [String: JSONValue] {
        let data = try JSONEncoder().encode(value)
        return try JSONDecoder().decode([String: JSONValue].self, from: data)
    }

    func decodeObject<T: Decodable>(_ type: T.Type) throws -> T {
        let data = try JSONEncoder().encode(self)
        return try JSONDecoder().decode(T.self, from: data)
    }
}

// MARK: - Auth DTOs

struct UserOut: Codable, Equatable {
    let id: String
    let email: String
    let is_admin: Bool?
}

struct AuthLoginRequest: Codable {
    let email: String
    let password: String
    let device_id: String?
    let device_name: String?
    let platform: String?
    let app_version: String?
    let os_version: String?
    let device_model: String?
    let client_type: String
}

struct AuthLoginResponse: Codable {
    let requires_2fa: Bool?
    let user: UserOut?
    let access_token: String?
    let refresh_token: String?
    let expires_in: Int?
    let device_id: String?
    let scopes: [String]?
    let challenge_token: String?
    let available_methods: [String]?
}

struct TwoFAVerifyRequest: Codable {
    let challenge_token: String
    let method: String
    let code: String
    let device_id: String?
    let device_name: String?
    let platform: String?
    let client_type: String
}

struct AuthRefreshRequest: Codable {
    let refresh_token: String
}

struct AuthTokenResponse: Codable {
    let user: UserOut
    let access_token: String
    let refresh_token: String
    let expires_in: Int
    let device_id: String
    let scopes: [String]?
}

struct AuthLogoutRequest: Codable {
    let refresh_token: String?
}

// MARK: - Sync DTOs

struct SyncLedgerOut: Codable, Identifiable, Equatable {
    let ledger_id: String
    let path: String
    let updated_at: String?
    let size: Int
    let metadata: [String: JSONValue]?
    let role: String

    var id: String { ledger_id }

    var displayName: String {
        if let name = metadata?["ledgerName"]?.stringValue, !name.isEmpty {
            return name
        }
        if let name = metadata?["name"]?.stringValue, !name.isEmpty {
            return name
        }
        return path.isEmpty ? ledger_id : path
    }

    var currencyCode: String? {
        metadata?["currency"]?.stringValue
    }
}

struct SyncChangeIn: Codable, Equatable {
    let operation_id: String?
    let ledger_id: String?
    let entity_type: String
    let entity_sync_id: String
    let action: String
    let payload: [String: JSONValue]
    let updated_at: String
    let scope: String?
}

struct SyncPushRequest: Codable {
    let return_results: Bool
    let device_id: String
    let changes: [SyncChangeIn]
}

struct SyncChangeOut: Codable, Equatable {
    let change_id: Int64
    let ledger_id: String?
    let entity_type: String
    let entity_sync_id: String
    let action: String
    let payload: [String: JSONValue]
    let updated_at: String
    let updated_by_device_id: String?
    let scope: String?
}

struct SyncPushItemResult: Codable, Equatable {
    let status: String
    let change_id: Int64?
    let reason: String?
    let winner: SyncChangeOut?
}

struct SyncPushResponse: Codable {
    let results: [SyncPushItemResult]?
    let accepted: Int
    let rejected: Int
    let conflict_count: Int?
    let server_cursor: Int64
    let server_timestamp: String
}

struct SyncPullResponse: Codable {
    let changes: [SyncChangeOut]
    let server_cursor: Int64
    let has_more: Bool
}

// MARK: - Attachment DTOs

struct AttachmentBatchExistsRequest: Codable {
    let ledger_id: String
    let sha256_list: [String]
}

struct AttachmentExistsItem: Codable, Equatable {
    let sha256: String
    let exists: Bool
    let file_id: String?
    let size: Int?
    let mime_type: String?
}

struct AttachmentBatchExistsResponse: Codable {
    let items: [AttachmentExistsItem]?
}

struct AttachmentUploadOut: Codable, Equatable {
    let file_id: String
    let ledger_id: String
    let sha256: String
    let size: Int
    let mime_type: String?
    let file_name: String?
    let created_at: String
}

struct BeeCountAttachmentRef: Codable, Equatable {
    var fileName: String
    var originalName: String?
    var fileSize: Int64?
    var width: Int?
    var height: Int?
    var sortOrder: Int?
    var cloudFileId: String?
    var cloudSha256: String?
}

// MARK: - Entity Payloads (camelCase wire format verified on v1.12.0)

struct BeeCountAccountPayload: Codable, Equatable {
    var syncId: String
    var name: String
    var type: String
    var currency: String
    var initialBalance: Double
    var note: String?
    var hidden: Bool?
}

struct BeeCountCategoryPayload: Codable, Equatable {
    var syncId: String
    var name: String
    var kind: String
    var level: Int?
    var sortOrder: Int?
    var icon: String?
    var iconType: String?
    var parentName: String?
    var parentSyncId: String?
}

struct BeeCountBudgetPayload: Codable, Equatable {
    var syncId: String
    var type: String
    var categoryId: String?
    var amount: Double
    var period: String
    var startDay: Int
    var enabled: Bool
    var ledgerSyncId: String?
}

struct BeeCountTransactionPayload: Codable, Equatable {
    var syncId: String
    var type: String
    var amount: Double
    var happenedAt: String
    var note: String?
    var categoryId: String?
    var categoryName: String?
    var categoryKind: String?
    var accountId: String?
    var accountName: String?
    var fromAccountId: String?
    var fromAccountName: String?
    var toAccountId: String?
    var toAccountName: String?
    var attachments: [BeeCountAttachmentRef]?
    var excludeFromStats: Bool?
    var excludeFromBudget: Bool?
    var currencyCode: String?
    var nativeAmount: Double?
    var ledgerSyncId: String?
}
