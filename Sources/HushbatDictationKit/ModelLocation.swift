import Foundation
import HushbatDictationCore

/// A folder bookmark survives renaming. A missing external drive never falls
/// back to internal storage or silently downloads another copy.
public struct ModelLocation {
    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "\(LocalFlowProfile.folder)/Models", directoryHint: .isDirectory)
    }
    public static func bookmark(for url: URL) throws -> Data {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw LocalFlowError.message("Choose a regular folder for \(LocalFlowProfile.displayName)'s model files.")
        }
        return try url.bookmarkData(options: [], includingResourceValuesForKeys: [.isDirectoryKey], relativeTo: nil)
    }
    public static func resolve(_ bookmark: Data) throws -> URL {
        var stale = false
        let url = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                          relativeTo: nil, bookmarkDataIsStale: &stale)
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw LocalFlowError.message("The model folder is unavailable. Reconnect its drive or choose another folder.")
        }
        // The caller stores a fresh bookmark when the user chooses the folder.
        // A resolvable stale bookmark remains usable, without rewriting settings.
        return url
    }
}
