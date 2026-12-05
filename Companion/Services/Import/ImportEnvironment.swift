import Foundation

/// Reads files for import. Tests use an in-memory implementation.
protocol FileReading: Sendable {
    /// Returns nil when no file exists at `url`.
    /// Throws when the file can't be read for any other reason,
    /// such as a permission error or a denied folder-access prompt.
    func data(at url: URL) throws -> Data?
}

struct LocalFileReader: FileReading {
    /// Reads without a `fileExists` check, because that returns false for files
    /// in folders the app can't reach, which would hide permission denials.
    /// Only "no such file" errors give nil.
    func data(at url: URL) throws -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch {
            if Self.isNoSuchFile(error) { return nil }
            throw error
        }
    }

    /// True for a missing file, or a path that goes through something that isn't a directory.
    private static func isNoSuchFile(_ error: any Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain,
            nsError.code == CocoaError.fileReadNoSuchFile.rawValue
                || nsError.code == CocoaError.fileNoSuchFile.rawValue
        {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain,
            nsError.code == Int(ENOENT) || nsError.code == Int(ENOTDIR)
        {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? any Error {
            return isNoSuchFile(underlying)
        }
        return false
    }
}

/// The home directory and file access that import sources read from.
struct ImportEnvironment: Sendable {
    var homeDirectory: URL
    var files: any FileReading

    static var live: ImportEnvironment {
        ImportEnvironment(homeDirectory: .homeDirectory, files: LocalFileReader())
    }

    /// A URL relative to the home directory.
    func url(_ relativePath: String) -> URL {
        homeDirectory.appending(path: relativePath)
    }

    /// The path, with the home directory shown as `~`.
    func displayPath(_ url: URL) -> String {
        let path = url.path(percentEncoded: false)
        var home = homeDirectory.path(percentEncoded: false)
        if home.hasSuffix("/") { home.removeLast() }
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    /// Reads and parses a JSON file.
    ///
    /// Returns nil without an issue when the file doesn't exist.
    /// Returns nil and appends an issue when the file can't be read
    /// or isn't valid JSON.
    func loadJSON(at url: URL, issues: inout [ImportIssue]) -> ImportJSON? {
        let data: Data
        do {
            guard let found = try files.data(at: url) else { return nil }
            data = found
        } catch {
            issues.append(
                ImportIssue(
                    location: displayPath(url),
                    message: "Couldn't read file: \(error.localizedDescription)"))
            return nil
        }
        do {
            return try ImportJSON(data: data)
        } catch {
            issues.append(
                ImportIssue(
                    location: displayPath(url), message: "Invalid JSON: \(Self.reason(for: error))"))
            return nil
        }
    }

    /// A short description of why a file isn't valid JSON.
    private static func reason(for error: any Error) -> String {
        if let decoding = error as? DecodingError {
            let context: DecodingError.Context
            switch decoding {
            case .typeMismatch(_, let value), .valueNotFound(_, let value),
                .keyNotFound(_, let value), .dataCorrupted(let value):
                context = value
            @unknown default:
                return error.localizedDescription
            }
            if let underlying = context.underlyingError {
                let description = (underlying as NSError).userInfo[NSDebugDescriptionErrorKey] as? String
                return description ?? underlying.localizedDescription
            }
            return context.debugDescription
        }
        return error.localizedDescription
    }
}
