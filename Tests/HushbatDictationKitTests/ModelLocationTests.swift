import Foundation
import Testing
@testable import HushbatDictationKit

@Test func modelFolderBookmarkFollowsTheChosenDirectoryAfterRename() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let original = root.appending(path: "models", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: original, withIntermediateDirectories: true)
    let bookmark = try ModelLocation.bookmark(for: original)
    let resolved = try ModelLocation.resolve(bookmark)
    #expect(resolved.resolvingSymlinksInPath().standardizedFileURL.path == original.resolvingSymlinksInPath().standardizedFileURL.path)

    let renamed = root.appending(path: "renamed-models", directoryHint: .isDirectory)
    try FileManager.default.moveItem(at: original, to: renamed)
    let afterRename = try ModelLocation.resolve(bookmark)
    #expect(afterRename.resolvingSymlinksInPath().standardizedFileURL.path == renamed.resolvingSymlinksInPath().standardizedFileURL.path)
    #expect(!FileManager.default.fileExists(atPath: original.path))
}

@Test func missingBookmarkedModelFolderFailsWithoutRecreationOrDefaultFallback() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appending(path: "external-models", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let bookmark = try ModelLocation.bookmark(for: folder)
    try FileManager.default.removeItem(at: folder)
    #expect(throws: (any Error).self) { try ModelLocation.resolve(bookmark) }
    #expect(!FileManager.default.fileExists(atPath: folder.path))
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
}

@Test func modelFolderSelectionRejectsSymbolicLinks() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appending(path: "real-models", directoryHint: .isDirectory)
    let link = root.appending(path: "linked-models")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
    #expect(throws: (any Error).self) { try ModelLocation.bookmark(for: link) }
    #expect(FileManager.default.fileExists(atPath: folder.path))
}

@Test func modelLocationRejectsFilesAndMalformedBookmarks() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appending(path: "not-a-directory")
    try Data("fixture".utf8).write(to: file)
    #expect(throws: (any Error).self) { try ModelLocation.bookmark(for: file) }
    #expect(throws: (any Error).self) { try ModelLocation.resolve(Data("invalid bookmark".utf8)) }
    // Even a valid Foundation bookmark cannot bypass ModelLocation's directory check.
    let fileBookmark = try file.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    #expect(throws: (any Error).self) { try ModelLocation.resolve(fileBookmark) }
}
