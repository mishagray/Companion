import Foundation

@testable import Companion

/// A `FileReading` that serves files from a dictionary keyed by absolute path.
struct InMemoryFiles: FileReading {
    var contents: [String: Data]
    var unreadable: Set<String>

    init(_ files: [String: String] = [:], unreadable: Set<String> = []) {
        contents = files.mapValues { Data($0.utf8) }
        self.unreadable = unreadable
    }

    func data(at url: URL) throws -> Data? {
        let path = url.path(percentEncoded: false)
        if unreadable.contains(path) {
            throw CocoaError(.fileReadNoPermission)
        }
        return contents[path]
    }
}

extension ImportEnvironment {
    static let testHome = "/Users/tester"

    static func test(
        _ files: [String: String] = [:], unreadable: Set<String> = []
    ) -> ImportEnvironment {
        ImportEnvironment(
            homeDirectory: URL(filePath: testHome, directoryHint: .isDirectory),
            files: InMemoryFiles(files, unreadable: unreadable)
        )
    }
}

/// A stdio server found by a scan, for model and store tests.
func makeDiscoveredServer(
    _ name: String,
    client: ImportClient = .claudeCode,
    origin: ImportOrigin = .user,
    command: String? = nil
) -> DiscoveredServer {
    DiscoveredServer(
        name: name,
        client: client,
        origins: [origin],
        configuration: .stdio(.init(command: command ?? name)),
        bearerToken: nil,
        warnings: []
    )
}
