import Foundation

/// Reads files for import. Tests use an in-memory implementation.
protocol FileReading: Sendable {
    /// Returns nil when no file exists at `url`.
    /// Throws when the file exists but can't be read.
    func data(at url: URL) throws -> Data?
}

struct LocalFileReader: FileReading {
    func data(at url: URL) throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
            return nil
        }
        return try Data(contentsOf: url)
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
            issues.append(ImportIssue(location: displayPath(url), message: "Invalid JSON"))
            return nil
        }
    }
}
