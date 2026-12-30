import Chatmail
import Foundation
import Testing
import UIKit
import UniformTypeIdentifiers

@testable import Digues

@MainActor
struct MessageCopyTests {
    private static func makeMessage(
        id: Int = 10,
        text: String = "",
        viewType: String,
        file: String? = nil,
        fileName: String? = nil,
        fileMime: String? = nil,
        downloadState: String? = "Done"
    ) throws -> ChatMessage {
        var json: [String: Any] = [
            "id": id,
            "chatId": 10,
            "fromId": 12,
            "text": text,
            "state": 10,
            "timestamp": 1,
            "sortTimestamp": 1,
            "receivedTimestamp": 1,
            "sender": [
                "id": 12,
                "displayName": "Peer",
                "address": "peer@example.org",
                "color": "#876492",
            ],
            "viewType": viewType,
            "dimensionsWidth": 0,
            "dimensionsHeight": 0,
            "isInfo": false,
            "systemMessageType": "Unknown",
        ]
        if let file { json["file"] = file }
        if let fileName { json["fileName"] = fileName }
        if let fileMime { json["fileMime"] = fileMime }
        if let downloadState { json["downloadState"] = downloadState }
        let data = try JSONSerialization.data(withJSONObject: json)
        return try JSONDecoder().decode(ChatMessage.self, from: data)
    }

    @Test(arguments: ["Image", "Gif", "Video", "File", "Audio", "Voice", "Sticker", "Vcard"])
    func canCopyFileAcceptsDownloadedAttachments(viewType: String) throws {
        let message = try Self.makeMessage(viewType: viewType, file: "/tmp/sample.bin", fileName: "sample.bin")
        #expect(MessageCopy.canCopyFile(message))
    }

    @Test func canCopyFileRejectsViewOnceUndownloadedAndPolls() throws {
        let viewOnce = try Self.makeMessage(
            viewType: "Image", file: "/tmp/secret.jpg", fileName: "\(MediaSpoiler.viewOncePrefix)secret.jpg")
        #expect(!MessageCopy.canCopyFile(viewOnce))

        let pending = try Self.makeMessage(
            viewType: "File", file: "/tmp/doc.pdf", fileName: "doc.pdf", downloadState: "Available")
        #expect(!MessageCopy.canCopyFile(pending))

        let poll = try Self.makeMessage(viewType: "Webxdc", file: "/tmp/poll.xdc", fileName: "poll.xdc")
        #expect(!MessageCopy.canCopyFile(poll, isPoll: true))
    }

    @Test func menuShowsCopyForCaptionlessMediaAndCopiesFileOnTap() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }

        let message = try Self.makeMessage(viewType: "Image", file: "/tmp/photo.jpg", fileName: "photo.jpg")
        let source = UIView(frame: CGRect(x: 100, y: 230, width: 160, height: 120))
        host.view.addSubview(source)
        let snapshot = UIGraphicsImageRenderer(size: source.bounds.size).image { source.layer.render(in: $0.cgContext) }
        let actions = ChatActions()
        let (copied, yieldCopied) = AsyncStream<Int>.makeStream()
        actions.copyFile = { yieldCopied.yield($0.id) }
        let menu = HistoryMessageMenu(
            message: message, actions: actions, snapshot: snapshot,
            originalFrame: { source.convert(source.bounds, to: window) },
            setExtracted: { source.isHidden = $0 })
        await KeyWindowTestLock.withLock {
            menu.show(over: host)
        }
        menu.view.layoutIfNeeded()

        func buttons(in view: UIView) -> [UIButton] {
            view.subviews.flatMap { ($0 as? UIButton).map { [$0] } ?? buttons(in: $0) }
        }
        let rows = buttons(in: menu.view).filter { $0.bounds.height >= 44 }
        let copyRow = try #require(rows.first { $0.accessibilityLabel == String(localized: "Copy") })
        copyRow.sendActions(for: .touchUpInside)
        var iterator = copied.makeAsyncIterator()
        #expect(await iterator.next() == message.id)
    }

    @Test func menuShowsBothCopyAndCopyFileForCaptionedFile() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }

        let message = try Self.makeMessage(
            id: 11, text: "Invoice attached", viewType: "File", file: "/tmp/invoice.pdf", fileName: "invoice.pdf")
        let source = UIView(frame: CGRect(x: 100, y: 230, width: 160, height: 80))
        host.view.addSubview(source)
        let snapshot = UIGraphicsImageRenderer(size: source.bounds.size).image { source.layer.render(in: $0.cgContext) }
        let menu = HistoryMessageMenu(
            message: message, actions: ChatActions(), snapshot: snapshot,
            originalFrame: { source.convert(source.bounds, to: window) },
            setExtracted: { source.isHidden = $0 })
        await KeyWindowTestLock.withLock {
            menu.show(over: host)
        }
        menu.view.layoutIfNeeded()
        defer { menu.close() }

        func buttons(in view: UIView) -> [UIButton] {
            view.subviews.flatMap { ($0 as? UIButton).map { [$0] } ?? buttons(in: $0) }
        }
        let labels = buttons(in: menu.view).filter { $0.bounds.height >= 44 }.compactMap(\.accessibilityLabel)
        #expect(labels.contains(String(localized: "Copy")))
        #expect(labels.contains(String(localized: "Copy File")))
        #expect(labels.contains(String(localized: "Save to Files")))
    }

    @Test func saveDestinationSplitsMediaAndDocuments() throws {
        let photo = try Self.makeMessage(viewType: "Image", file: "/tmp/a.jpg")
        let video = try Self.makeMessage(viewType: "Video", file: "/tmp/b.mp4")
        let pdf = try Self.makeMessage(viewType: "File", file: "/tmp/c.pdf")
        let voice = try Self.makeMessage(viewType: "Voice", file: "/tmp/d.ogg")
        #expect(MessageSave.destination(for: photo) == .photos)
        #expect(MessageSave.destination(for: video) == .photos)
        #expect(MessageSave.destination(for: pdf) == .files)
        #expect(MessageSave.destination(for: voice) == .files)
    }

    @Test func pasteboardHasAttachmentDistinguishesFilesFromPlainText() async throws {
        let pasteboard = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: pasteboard.name) }

        pasteboard.string = "Just a normal message"
        #expect(!MessageCopy.pasteboardHasAttachment(pasteboard))

        // Safari (webarchive + plain text) and Mail (flat-rtfd + plain text) must stay text pastes.
        #expect(MessageCopy.pasteableFileType(in: ["com.apple.webarchive", UTType.utf8PlainText.identifier]) == nil)
        #expect(MessageCopy.pasteableFileType(in: ["com.apple.flat-rtfd", UTType.utf8PlainText.identifier]) == nil)
        pasteboard.setItems([
            [
                "com.apple.webarchive": Data([0x62, 0x70, 0x6C, 0x69, 0x73, 0x74]),
                UTType.utf8PlainText.identifier: Data("Copied from Safari".utf8),
            ]
        ])
        #expect(!MessageCopy.pasteboardHasAttachment(pasteboard))

        // Standalone vCard stays pasteable as an attachment.
        #expect(MessageCopy.pasteableFileType(in: [UTType.vCard.identifier]) == .vCard)

        let pdfData = Data("%PDF-1.4\n%%EOF\n".utf8)
        let provider = NSItemProvider()
        provider.suggestedName = "Invoice"
        provider.registerDataRepresentation(forTypeIdentifier: UTType.pdf.identifier, visibility: .all) { done in
            done(pdfData, nil)
            return nil
        }
        pasteboard.itemProviders = [provider]
        #expect(MessageCopy.pasteboardHasAttachment(pasteboard))

        let attachment = try await AttachmentExport.writePastedFile(pdfData, type: .pdf, suggestedName: "Report.final")
        defer { try? FileManager.default.removeItem(at: attachment.url.deletingLastPathComponent()) }
        #expect(attachment.viewtype == "File")
        #expect(attachment.filename == "Report.final.pdf")
        #expect(try Data(contentsOf: attachment.url) == pdfData)
    }

    @Test func copyFileWritesImageAndPDFToPasteboard() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "digues-copy-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let pasteboard = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: pasteboard.name) }

        // JPEG image
        let imageURL = dir.appending(path: "sample.jpg")
        let rendered = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        let jpeg = try #require(rendered.jpegData(compressionQuality: 0.9))
        try jpeg.write(to: imageURL)
        let imageMessage = try Self.makeMessage(
            viewType: "Image", file: imageURL.path, fileName: "sample.jpg", fileMime: "image/jpeg")
        let copiedImage = await MessageCopy.copyFile(imageMessage, to: pasteboard)
        #expect(copiedImage)
        #expect(pasteboard.hasImages)
        #expect(pasteboard.data(forPasteboardType: UTType.jpeg.identifier) == jpeg)

        // PDF document
        let pdfURL = dir.appending(path: "blob_1234.pdf")
        let pdfData = Data("%PDF-1.4\n%%EOF\n".utf8)
        try pdfData.write(to: pdfURL)
        let pdfMessage = try Self.makeMessage(
            viewType: "File", file: pdfURL.path, fileName: "Report 2026.pdf", fileMime: "application/pdf")
        let copiedPDF = await MessageCopy.copyFile(pdfMessage, to: pasteboard)
        #expect(copiedPDF)
        #expect(pasteboard.itemProviders.first?.suggestedName == "Report 2026")
        #expect(pasteboard.data(forPasteboardType: UTType.pdf.identifier) == pdfData)
    }
}
