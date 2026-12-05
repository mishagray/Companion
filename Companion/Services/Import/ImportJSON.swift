import Foundation

/// A JSON value read from another client's config file.
///
/// Import doesn't decode these files with `MCP.Value`,
/// because `MCP.Value` decodes strings that look like data URLs as `.data`.
enum ImportJSON: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([ImportJSON])
    case object([String: ImportJSON])

    init(data: Data) throws {
        self = try JSONDecoder().decode(ImportJSON.self, from: data)
    }

    subscript(key: String) -> ImportJSON? {
        if case .object(let object) = self { return object[key] }
        return nil
    }

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    var arrayValue: [ImportJSON]? {
        if case .array(let value) = self { return value }
        return nil
    }

    var objectValue: [String: ImportJSON]? {
        if case .object(let value) = self { return value }
        return nil
    }

    /// Strings, numbers, and booleans as text.
    /// Some configs write `args` and `env` values as numbers or booleans.
    var scalarText: String? {
        switch self {
        case .string(let value):
            return value
        case .number(let value):
            if value.rounded() == value, abs(value) < 1e15 {
                return String(Int(value))
            }
            return String(value)
        case .bool(let value):
            return value ? "true" : "false"
        case .null, .array, .object:
            return nil
        }
    }
}

extension ImportJSON: Decodable {
    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([ImportJSON].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: ImportJSON].self))
        }
    }
}
