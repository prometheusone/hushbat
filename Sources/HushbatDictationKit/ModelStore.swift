import HushbatDictationCore
import CryptoKit
import Foundation

public struct ModelStore: Sendable {
    /// Components that are installed and checked together.
    public struct Profile: Equatable, Sendable {
        public let components: [Component]
        public init(_ components: [Component]) { self.components = components }

        /// Both live recognizers.
        public static let speech = Profile([.whisper, .streaming])
    }

    /// One model on disk: a folder directly below the model root. The three speech models
    /// are defined here. A host app that keeps models of its own in the same checked store
    /// defines them and passes them to `init(root:adding:components:)`.
    public struct Component: Hashable, Sendable {
        public let rawValue: String
        public let folder: String
        public let title: String

        public init(rawValue: String, folder: String, title: String) {
            self.rawValue = rawValue
            self.folder = folder
            self.title = title
        }

        public static let whisper = Component(rawValue: "whisper", folder: "speech", title: "Whisper large-v3-turbo · multilingual")
        public static let streaming = Component(rawValue: "streaming", folder: "streaming", title: "Nemotron · live English")
        public static let finalSpeech = Component(rawValue: "finalSpeech", folder: "final", title: "Parakeet Ultra · final text")
        public static let speech: [Component] = [.whisper, .streaming, .finalSpeech]

        fileprivate var prefix: String { folder + "/" }
    }

    /// Missing or hash-invalid assets require an explicit installation/repair action.
    public struct RepairRequired: LocalizedError, Equatable, Sendable {
        public let component: Component
        public let path: String

        public var errorDescription: String? {
            "Model file missing or damaged: \(path). Choose Repair models to download a verified replacement."
        }
    }

    public struct Manifest: Decodable, Sendable {
        public let version: Int
        public let speechModel: String
        public let streamingModel: String
        public let finalSpeechModel: String
        public let files: [ModelFile]
        public var totalBytes: Int64 { files.reduce(0) { $0 + $1.bytes } }
    }

    public struct ModelFile: Decodable, Sendable {
        public let path: String
        public let url: URL
        public let bytes: Int64
        public let sha256: String

        public init(path: String, url: URL, bytes: Int64, sha256: String) {
            self.path = path
            self.url = url
            self.bytes = bytes
            self.sha256 = sha256
        }
    }

    public let root: URL
    public let manifest: Manifest
    /// The components this store knows, in the order they are listed.
    public let components: [Component]
    private let assets: [(component: Component, file: ModelFile)]
    public var speechFolder: URL { root.appending(path: "speech", directoryHint: .isDirectory) }
    public var streamingFolder: URL { root.appending(path: "streaming", directoryHint: .isDirectory) }
    public var finalSpeechFolder: URL { root.appending(path: "final", directoryHint: .isDirectory) }

    /// Read once. The manifest ships inside the bundle, so it cannot change while
    /// running, and stores are created on the main actor and while views render.
    private static let packagedManifest = Result<Manifest, any Error> {
        guard let url = Bundle.module.url(forResource: "models", withExtension: "json") else {
            throw LocalFlowError.message("The packaged model manifest is missing. Rebuild \(LocalFlowProfile.displayName).")
        }
        return try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: url))
    }

    /// The three speech models of the packaged manifest.
    public init(root: URL? = nil) throws {
        try self.init(root: root ?? ModelLocation.defaultURL, manifest: Self.packagedManifest.get())
    }

    /// The speech models plus a host app's own, installed and checked by the same rules.
    /// Every added file must lie in the folder of one of the added components.
    public init(root: URL? = nil, adding files: [ModelFile], components added: [Component]) throws {
        let packaged = try Self.packagedManifest.get()
        let manifest = Manifest(version: packaged.version, speechModel: packaged.speechModel,
                                streamingModel: packaged.streamingModel, finalSpeechModel: packaged.finalSpeechModel,
                                files: packaged.files + files)
        try self.init(root: root ?? ModelLocation.defaultURL, manifest: manifest, components: Component.speech + added)
    }

    init(root: URL, manifest: Manifest, components: [Component] = Component.speech) throws {
        guard manifest.version == 2, !manifest.files.isEmpty else {
            throw LocalFlowError.message("Unsupported model manifest.")
        }
        guard Set(components.map(\.rawValue)).count == components.count,
              Set(components.map(\.folder)).count == components.count,
              components.allSatisfy({ !$0.rawValue.isEmpty && !$0.folder.isEmpty && $0.folder != ".." && !$0.folder.contains("/") }) else {
            throw LocalFlowError.message("The model store was given an invalid component.")
        }
        self.components = components
        assets = try manifest.files.map { file in
            guard !file.path.hasPrefix("/"), !file.path.split(separator: "/").contains(".."),
                  let component = components.first(where: { file.path.hasPrefix($0.prefix) }),
                  file.url.scheme == "https", file.url.host == "huggingface.co",
                  file.bytes > 0, file.sha256.count == 64,
                  file.sha256.allSatisfy({ $0.isHexDigit }) else {
                throw LocalFlowError.message("The model manifest contains an invalid file.")
            }
            return (component, file)
        }
        self.root = root
        self.manifest = manifest
    }

    func requiredFiles(for profile: Profile) -> [ModelFile] {
        let components = profile.components
        return assets.compactMap { components.contains($0.component) ? $0.file : nil }
    }

    func requiredFiles(for component: Component) -> [ModelFile] {
        assets.compactMap { $0.component == component ? $0.file : nil }
    }

    public func downloadBytes(for profile: Profile = .speech) -> Int64 {
        requiredFiles(for: profile).reduce(0) { $0 + $1.bytes }
    }

    public func downloadBytes(component: Component) -> Int64 {
        requiredFiles(for: component).reduce(0) { $0 + $1.bytes }
    }

    /// Fast size-only inventory, not model readiness. Loading must verify hashes,
    /// and UI repair actions must use the resulting component readiness.
    public func filesPresent(for profile: Profile = .speech) -> Bool {
        profile.components.allSatisfy(filesPresent(component:))
    }

    public func filesPresent(component: Component) -> Bool {
        let files = requiredFiles(for: component)
        return !files.isEmpty && files.allSatisfy(hasExpectedSize)
    }

    private func hasExpectedSize(_ file: ModelFile) -> Bool {
        let attributes = try? FileManager.default.attributesOfItem(atPath: root.appending(path: file.path).path)
        return attributes?[.type] as? FileAttributeType == .typeRegular &&
            (attributes?[.size] as? NSNumber)?.int64Value == file.bytes
    }

    public func inventory() -> [Component: ModelPlanRow] {
        var result: [Component: ModelPlanRow] = [:]
        for component in components {
            let files = requiredFiles(for: component)
            guard !files.isEmpty else { continue }
            let missing = files.reduce(Int64(0)) { $0 + (hasExpectedSize($1) ? 0 : $1.bytes) }
            result[component] = ModelPlanRow(component: component, totalBytes: downloadBytes(component: component), missingBytes: missing)
        }
        return result
    }

    /// Executed off the main actor before model loading. No network is used here.
    public func verify(for profile: Profile = .speech) throws {
        for component in profile.components { try verify(component: component) }
    }

    /// Verify just the capability being loaded: an absent alternative never gates it.
    public func verify(component: Component) throws {
        let files = requiredFiles(for: component)
        guard !files.isEmpty else {
            throw LocalFlowError.message("The packaged model manifest has no files for \(component.rawValue). Rebuild \(LocalFlowProfile.displayName).")
        }
        for file in files {
            try Task.checkCancellation()
            guard try isValid(file) else {
                throw RepairRequired(component: component, path: file.path)
            }
        }
    }

    public enum InstallStep: Equatable, Sendable {
        case checking, downloading, verified
    }

    /// The only application code allowed to download. Called by explicit setup, never by dictation.
    public func install(for profile: Profile = .speech,
                        progress: @escaping @Sendable (Double, String) -> Void) async throws {
        try await install(files: requiredFiles(for: profile)) { fraction, step, path in
            let action = switch step {
            case .checking: "Checking"
            case .downloading: "Downloading"
            case .verified: "Verified"
            }
            progress(fraction, "\(action) \(path)")
        }
    }

    /// Explicit repair can target one engine while leaving other local models alone.
    public func install(component: Component,
                        progress: @MainActor @Sendable (Double, InstallStep) -> Void) async throws {
        let files = requiredFiles(for: component)
        guard !files.isEmpty else {
            throw LocalFlowError.message("The packaged model manifest has no files for \(component.rawValue). Rebuild \(LocalFlowProfile.displayName).")
        }
        try await install(files: files) { fraction, step, _ in
            await progress(fraction, step)
        }
    }

    private func install(files: [ModelFile],
                         progress: @Sendable (Double, InstallStep, String) async -> Void) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let totalBytes = files.reduce(Int64(0)) { $0 + $1.bytes }
        // Hash every file once. This pass decides what is downloaded and how much room it needs.
        var completed: Int64 = 0
        var missing: [ModelFile] = []
        for file in files {
            try Task.checkCancellation()
            await progress(Double(completed) / Double(totalBytes), .checking, file.path)
            if (try? isValid(file)) == true { completed += file.bytes } else { missing.append(file) }
        }
        // A cancelled hash reads as a missing file; it must not become a download.
        try Task.checkCancellation()
        let needed = missing.reduce(Int64(0)) { $0 + $1.bytes }
        let capacity = try root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        if let capacity, capacity < needed + 128 * 1_024 * 1_024 {
            throw LocalFlowError.message("There is not enough free space in the selected model folder. Free space or choose another folder, then retry.")
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 120
        configuration.timeoutIntervalForResource = 3_600
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        for file in missing {
            try Task.checkCancellation()
            let destination = root.appending(path: file.path)
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            await progress(Double(completed) / Double(totalBytes), .downloading, file.path)
            try Task.checkCancellation()
            let (temporary, response) = try await session.download(from: file.url)
            defer { try? FileManager.default.removeItem(at: temporary) }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  try digest(at: temporary) == file.sha256 else {
                throw LocalFlowError.message("The download of \(file.path) could not be verified. Setup can be retried.")
            }
            try Task.checkCancellation()
            if FileManager.default.fileExists(atPath: destination.path) {
                _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
            } else {
                try FileManager.default.moveItem(at: temporary, to: destination)
            }
            completed += file.bytes
            await progress(Double(completed) / Double(totalBytes), .verified, file.path)
        }
    }

    private func isValid(_ file: ModelFile) throws -> Bool {
        let url = root.appending(path: file.path)
        guard hasExpectedSize(file) else { return false }
        return try digest(at: url) == file.sha256
    }

    private func digest(at url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        // Foundation hands back each chunk autoreleased. Without a pool per chunk the
        // whole file stays in memory until this returns: 3.2 GB measured for a 3 GB file.
        while try autoreleasepool(invoking: {
            guard let data = try handle.read(upToCount: 1_048_576), !data.isEmpty else { return false }
            hash.update(data: data)
            return true
        }) { try Task.checkCancellation() }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

public enum LocalFlowError: LocalizedError, Sendable {
    case message(String)
    public var errorDescription: String? {
        switch self { case .message(let text): text }
    }
}
