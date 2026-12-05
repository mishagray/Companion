import Foundation
import Testing

@testable import Companion

struct LocalFileReaderTests {
    private func withTemporaryDirectory(_ body: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "LocalFileReaderTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory)
    }

    @Test func missingFileReturnsNil() throws {
        try withTemporaryDirectory { directory in
            let data = try LocalFileReader().data(at: directory.appending(path: "missing.json"))
            #expect(data == nil)
        }
    }

    @Test func existingFileReturnsItsData() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appending(path: "a.json")
            try Data("{}".utf8).write(to: url)
            let data = try LocalFileReader().data(at: url)
            #expect(data == Data("{}".utf8))
        }
    }

    @Test func pathThroughARegularFileReturnsNil() throws {
        try withTemporaryDirectory { directory in
            let file = directory.appending(path: "plain")
            try Data("x".utf8).write(to: file)
            let data = try LocalFileReader().data(at: file.appending(path: ".mcp.json"))
            #expect(data == nil)
        }
    }

    @Test func unreadableDirectoryThrows() throws {
        try withTemporaryDirectory { directory in
            let locked = directory.appending(path: "locked", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
            let url = locked.appending(path: "a.json")
            try Data("{}".utf8).write(to: url)
            let path = locked.path(percentEncoded: false)
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)
            defer {
                try? FileManager.default.setAttributes(
                    [.posixPermissions: 0o755], ofItemAtPath: path)
            }
            var thrown: (any Error)?
            do { _ = try LocalFileReader().data(at: url) } catch { thrown = error }
            #expect(thrown != nil)
        }
    }
}
