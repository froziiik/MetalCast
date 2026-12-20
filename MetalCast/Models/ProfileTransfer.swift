import Foundation

/// Coding key that accepts any JSON member name, used to preserve unknown fields.
struct AnyCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int?

    init?(stringValue: String) {
        self.stringValue = stringValue
        self.intValue = nil
    }

    init?(intValue: Int) {
        self.stringValue = String(intValue)
        self.intValue = intValue
    }

    init(_ string: String) {
        self.stringValue = string
        self.intValue = nil
    }
}

/// Minimal JSON value used to carry unknown fields from newer profile files verbatim.
enum JSONValue: Codable, Equatable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value in profile file"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }
}

/// Versioned envelope written by **Export Profiles…**. Readers also accept a bare `[GameProfile]` array.
struct ProfileExportEnvelope: Codable, Equatable, Sendable {
    static let currentVersion = 1
    var version: Int = ProfileExportEnvelope.currentVersion
    var profiles: [GameProfile]
}

struct ProfileImportResult: Equatable, Sendable {
    var added: Int
    var updated: Int

    var total: Int { added + updated }
}

enum ProfileTransferError: LocalizedError, Equatable {
    case emptyImport

    var errorDescription: String? {
        switch self {
        case .emptyImport:
            return "The selected file does not contain any MetalCast profiles."
        }
    }
}

extension GameProfile: Codable {
    private static let knownProfileKeys: Set<String> = ["id", "name", "settings", "isBuiltIn"]

    private enum Keys {
        static let id = AnyCodingKey("id")
        static let name = AnyCodingKey("name")
        static let settings = AnyCodingKey("settings")
        static let isBuiltIn = AnyCodingKey("isBuiltIn")
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: AnyCodingKey.self)
        id = try container.decode(UUID.self, forKey: Keys.id)
        name = try container.decode(String.self, forKey: Keys.name)
        settings = try container.decode(RenderSettings.self, forKey: Keys.settings)
        isBuiltIn = try container.decodeIfPresent(Bool.self, forKey: Keys.isBuiltIn) ?? false

        // Keep profile-level members that this version does not know about.
        var extras: [String: JSONValue] = [:]
        for key in container.allKeys where !Self.knownProfileKeys.contains(key.stringValue) {
            extras[key.stringValue] = try container.decode(JSONValue.self, forKey: key)
        }
        unknownProfileFields = extras

        // Keep settings-level members that RenderSettings does not know about.
        let rawSettings = try container.decode([String: JSONValue].self, forKey: Keys.settings)
        let knownSettings = try Self.jsonObject(from: settings)
        unknownSettingsFields = rawSettings.filter { knownSettings[$0.key] == nil }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: AnyCodingKey.self)
        try container.encode(id, forKey: Keys.id)
        try container.encode(name, forKey: Keys.name)
        try container.encode(isBuiltIn, forKey: Keys.isBuiltIn)

        var settingsObject = try Self.jsonObject(from: settings)
        for (key, value) in unknownSettingsFields where settingsObject[key] == nil {
            settingsObject[key] = value
        }
        try container.encode(settingsObject, forKey: Keys.settings)

        for (key, value) in unknownProfileFields where !Self.knownProfileKeys.contains(key) {
            try container.encode(value, forKey: AnyCodingKey(key))
        }
    }

    private static func jsonObject(from settings: RenderSettings) throws -> [String: JSONValue] {
        let data = try JSONEncoder().encode(settings)
        return try JSONDecoder().decode([String: JSONValue].self, from: data)
    }
}
