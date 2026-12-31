import Foundation
import Testing
import UniformTypeIdentifiers

@testable import Digues

struct ShareFileTypeTests {
    @Test(arguments: [
        "com.apple.linkpresentation.metadata",
        "com.apple.property-list",
        "com.apple.binary-property-list",
    ])
    func skipsMetadataAndPropertyLists(identifier: String) throws {
        let type = try #require(UTType(identifier))
        #expect(ShareHandoff.fileType(in: [type], suggestedName: nil) == nil)
    }

    @Test func skipsLinkMetadataNextToURL() throws {
        let metadata = try #require(UTType("com.apple.linkpresentation.metadata"))
        #expect(ShareHandoff.fileType(in: [.url, metadata], suggestedName: nil) == nil)
    }

    @Test func skipsDynamicTypes() throws {
        let dynamic = try #require(UTType(filenameExtension: "zzqq"))
        #expect(dynamic.isDynamic)
        #expect(ShareHandoff.fileType(in: [dynamic], suggestedName: "file.zzqq") == nil)
    }

    @Test func acceptsBareDataOnlyWhenSuggestedNameHasExtension() {
        #expect(ShareHandoff.fileType(in: [.data], suggestedName: nil) == nil)
        #expect(ShareHandoff.fileType(in: [.data], suggestedName: "image_2026") == nil)
        #expect(ShareHandoff.fileType(in: [.data], suggestedName: "report.zip") == .data)
    }

    @Test func prefersConcreteTypeOverBareData() {
        #expect(ShareHandoff.fileType(in: [.data, .png], suggestedName: "photo.png") == .png)
    }

    @Test func picksImageTypeFromUIImageProviders() {
        let types = [UTType("com.apple.uikit.image"), UTType.heic, UTType.png].compactMap { $0 }
        #expect(ShareHandoff.fileType(in: types, suggestedName: nil) == .heic)
    }

    @Test(arguments: [
        ([UTType.pdf, UTType.url], UTType.pdf),
        ([UTType.jpeg], UTType.jpeg),
        ([UTType.zip], UTType.zip),
        ([UTType.plainText], nil),
    ])
    func picksExpectedAttachmentType(types: [UTType], expected: UTType?) {
        #expect(ShareHandoff.fileType(in: types, suggestedName: nil) == expected)
    }

    @Test func keepsWalletPass() throws {
        let pass = try #require(UTType("com.apple.pkpass"))
        #expect(ShareHandoff.fileType(in: [pass], suggestedName: nil) == pass)
    }

    @Test(arguments: [
        ("/tmp/Document", nil as String?, UTType.png, "Document.png"),
        ("/tmp/Document", "photo" as String?, UTType.png, "photo.png"),
        ("/tmp/Document", "photo.png" as String?, UTType.png, "photo.png"),
        ("/tmp/image.jpg", nil as String?, UTType.jpeg, "image.jpg"),
        ("/tmp/Document", "../evil" as String?, UTType.pdf, "evil.pdf"),
    ])
    func buildsSafeFileName(path: String, suggestedName: String?, type: UTType?, expected: String) {
        let name = ShareHandoff.fileName(source: URL(filePath: path), suggestedName: suggestedName, type: type)
        #expect(name == expected)
    }
}
