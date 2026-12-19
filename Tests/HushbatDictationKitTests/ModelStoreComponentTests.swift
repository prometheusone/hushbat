import CryptoKit
import Foundation
import Testing
@testable import HushbatDictationKit

@Test func packagedManifestListsTheThreeSpeechModelsOnly() throws {
    let store = try ModelStore()
    #expect(store.components == ModelStore.Component.speech)
    #expect(Set(store.manifest.files.map { String($0.path.prefix { $0 != "/" }) }) == ["speech", "streaming", "final"])
    #expect(Set(store.inventory().keys) == Set(ModelStore.Component.speech))
    #expect(store.requiredFiles(for: .speech).allSatisfy { $0.path.hasPrefix("speech/") || $0.path.hasPrefix("streaming/") })
}

@Test func hostComponentIsInstalledAndCheckedByTheSameRules() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let data = Data("fixture".utf8)
    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    let extra = ModelStore.Component(rawValue: "extra", folder: "extra", title: "Extra")
    let file = ModelStore.ModelFile(path: "extra/model", url: URL(string: "https://huggingface.co/fixture/extra/model")!,
                                    bytes: Int64(data.count), sha256: digest)
    let store = try ModelStore(root: root, adding: [file], components: [extra])
    #expect(store.components == ModelStore.Component.speech + [extra])
    #expect(store.downloadBytes(component: extra) == Int64(data.count))
    #expect(!store.filesPresent(component: extra))
    #expect(throws: ModelStore.RepairRequired.self) { try store.verify(component: extra) }
    try FileManager.default.createDirectory(at: root.appending(path: "extra"), withIntermediateDirectories: true)
    try data.write(to: root.appending(path: "extra/model"))
    try store.verify(component: extra)

    // A store that was not given the component has no files for it: nothing passes by being empty.
    let speechOnly = try ModelStore(root: root)
    #expect(!speechOnly.filesPresent(component: extra))
    #expect(throws: LocalFlowError.self) { try speechOnly.verify(component: extra) }
}

@Test func addedFilesMustBelongToAnAddedComponentAndFoldersMustBeDistinct() {
    let file = ModelStore.ModelFile(path: "elsewhere/model", url: URL(string: "https://huggingface.co/fixture/model")!,
                                    bytes: 1, sha256: String(repeating: "a", count: 64))
    let extra = ModelStore.Component(rawValue: "extra", folder: "extra", title: "Extra")
    #expect(throws: LocalFlowError.self) { try ModelStore(adding: [file], components: [extra]) }
    let clash = ModelStore.Component(rawValue: "clash", folder: "speech", title: "Clash")
    #expect(throws: LocalFlowError.self) { try ModelStore(adding: [], components: [clash]) }
    let nested = ModelStore.Component(rawValue: "nested", folder: "a/b", title: "Nested")
    #expect(throws: LocalFlowError.self) { try ModelStore(adding: [], components: [nested]) }
}
