import Chatmail
import Foundation
import UIKit
import UniformTypeIdentifiers

/// Copies downloaded message attachments (images, GIFs, videos, audio, documents) to a pasteboard.
enum MessageCopy {
    /// Files up to this size are loaded eagerly so the pasteboard keeps their bytes even if the app exits.
    nonisolated static let eagerByteLimit = 25 * 1024 * 1024

    /// Whether the message carries a downloaded local file that can be copied to the pasteboard.
    nonisolated static func canCopyFile(
        _ message: ChatMessage,
        isPoll: Bool = false,
        isNativeCard: Bool = false
    ) -> Bool {
        guard !message.isViewOnce, !message.isInfo, !isPoll, !isNativeCard else { return false }
        guard let file = message.file, !file.isEmpty else { return false }
        return (message.downloadState ?? "Done") == "Done"
    }

    /// Secondary row title when a message has both caption text and a copyable attachment.
    nonisolated static func fileCopyLabel(for message: ChatMessage) -> String {
        switch message.viewType {
        case "Image", "Gif", "Sticker":
            return String(localized: "Copy Image")
        default:
            return String(localized: "Copy File")
        }
    }

    /// Best-effort UTType for a message attachment from its MIME type, filename extension, or viewType.
    nonisolated static func resolveUTType(for message: ChatMessage, fileURL: URL) -> UTType {
        if let mime = message.fileMime?.trimmingCharacters(in: .whitespacesAndNewlines), !mime.isEmpty,
            let type = UTType(mimeType: mime), type != .data, !type.isDynamic
        {
            return type
        }
        let nameExt = message.fileName.map { URL(filePath: $0).pathExtension } ?? ""
        if !nameExt.isEmpty, let type = UTType(filenameExtension: nameExt), type != .data {
            return type
        }
        let fileExt = fileURL.pathExtension
        if !fileExt.isEmpty, let type = UTType(filenameExtension: fileExt), type != .data {
            return type
        }
        switch message.viewType {
        case "Image": return .image
        case "Gif": return .gif
        case "Video": return .mpeg4Movie
        case "Audio", "Voice": return .audio
        case "Vcard": return .vCard
        case "Sticker": return message.isLottieSticker ? .gzip : .webP
        default: return .data
        }
    }

    /// Filename stem passed as `NSItemProvider.suggestedName` so Files, Mail, and Notes keep the original name.
    nonisolated static func suggestedFileName(for message: ChatMessage, fileURL: URL) -> String? {
        let raw = (message.fileName?.isEmpty == false ? message.fileName : nil) ?? fileURL.lastPathComponent
        let stem = URL(filePath: raw).deletingPathExtension().lastPathComponent
        return stem.isEmpty ? nil : stem
    }

    /// True when the pasteboard advertises an image or non-text file attachment without reading its contents.
    @MainActor static func pasteboardHasAttachment(_ pasteboard: UIPasteboard = .general) -> Bool {
        if pasteboard.hasImages { return true }
        return pasteableFileType(in: pasteboard.types) != nil
    }

    private nonisolated static let richTextMarkers: Set<String> = [
        "com.apple.webarchive",
        "com.apple.flat-rtfd",
        UTType.html.identifier,
        UTType.rtf.identifier,
        UTType.rtfd.identifier,
    ]

    private nonisolated static let pasteableDocumentIdentifiers: Set<String> = [
        "com.microsoft.word.doc",
        "org.openxmlformats.wordprocessingml.document",
        "com.microsoft.excel.xls",
        "org.openxmlformats.spreadsheetml.sheet",
        "com.microsoft.powerpoint.ppt",
        "org.openxmlformats.presentationml.presentation",
        "com.apple.iwork.pages.sffpages",
        "com.apple.iwork.numbers.sffnumbers",
        "com.apple.iwork.keynote.sffkey",
    ]

    /// First concrete non-text file UTType advertised by a pasteboard or item provider, or nil for plain/rich text and URLs.
    nonisolated static func pasteableFileType(in typeIdentifiers: [String]) -> UTType? {
        let types = typeIdentifiers.compactMap(UTType.init)
        if let image = types.first(where: { $0.conforms(to: .image) }) { return image }
        // Text/rich-text/URL copies (including Safari webarchive and Mail flat-rtfd) must stay text pastes.
        let carriesTextOrURL = types.contains { type in
            if richTextMarkers.contains(type.identifier) { return true }
            if type.conforms(to: .vCard) { return false }
            if type.conforms(to: .plainText) || type.conforms(to: .text) { return true }
            if type.conforms(to: .url) && !type.conforms(to: .fileURL) { return true }
            return false
        }
        if carriesTextOrURL { return nil }
        return types.first { type in
            guard !type.isDynamic, !richTextMarkers.contains(type.identifier) else { return false }
            if type.conforms(to: .movie) || type.conforms(to: .video) || type.conforms(to: .audio)
                || type.conforms(to: .pdf) || type.conforms(to: .archive) || type.conforms(to: .vCard)
                || type.conforms(to: .spreadsheet) || type.conforms(to: .presentation)
                || type.conforms(to: .epub) || type.conforms(to: .diskImage) || type.conforms(to: .fileURL)
            {
                return true
            }
            return pasteableDocumentIdentifiers.contains(type.identifier)
        }
    }

    private enum Payload: Sendable {
        case items([[String: Data]])
        case fileData(data: Data, typeIdentifier: String, suggestedName: String?)
        case fileURL(url: URL, typeIdentifier: String, suggestedName: String?)
    }

    /// Reads the message's attachment off the main actor and publishes it to `pasteboard`.
    @MainActor @discardableResult
    static func copyFile(_ message: ChatMessage, to pasteboard: UIPasteboard = .general) async -> Bool {
        guard canCopyFile(message), let path = message.file else { return false }
        let fileURL = URL(filePath: path)
        let type = resolveUTType(for: message, fileURL: fileURL)
        let suggestedName = suggestedFileName(for: message, fileURL: fileURL)
        guard let payload = await preparePayload(fileURL: fileURL, type: type, suggestedName: suggestedName),
            !Task.isCancelled
        else {
            return false
        }
        switch payload {
        case .items(let items):
            pasteboard.setItems(items)
        case .fileData(let data, let typeIdentifier, let suggestedName):
            pasteboard.itemProviders = [
                Self.makeDataProvider(data: data, typeIdentifier: typeIdentifier, suggestedName: suggestedName)
            ]
        case .fileURL(let url, let typeIdentifier, let suggestedName):
            pasteboard.itemProviders = [
                Self.makeFileProvider(url: url, typeIdentifier: typeIdentifier, suggestedName: suggestedName)
            ]
        }
        return true
    }

    /// Built off `@MainActor` so pasteboard XPC callbacks never trip Swift 6 main-actor isolation checks.
    nonisolated private static func makeDataProvider(
        data: Data, typeIdentifier: String, suggestedName: String?
    ) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = suggestedName
        provider.registerDataRepresentation(forTypeIdentifier: typeIdentifier, visibility: .all) { completion in
            completion(data, nil)
            return nil
        }
        return provider
    }

    nonisolated private static func makeFileProvider(
        url: URL, typeIdentifier: String, suggestedName: String?
    ) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = suggestedName
        provider.registerFileRepresentation(
            forTypeIdentifier: typeIdentifier, fileOptions: [], visibility: .all
        ) { completion in
            completion(url, false, nil)
            return nil
        }
        return provider
    }

    @concurrent private static func preparePayload(
        fileURL: URL, type: UTType, suggestedName: String?
    ) async -> Payload? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let fileSize = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        // shortcut: lazy >25 MB copies are lost once the app exits or the blob is deleted, revisit if users report it
        if fileSize > eagerByteLimit, !type.conforms(to: .image) {
            return .fileURL(url: fileURL, typeIdentifier: type.identifier, suggestedName: suggestedName)
        }
        guard let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe), !data.isEmpty else {
            return nil
        }
        if type.conforms(to: .gif) {
            return .items([[UTType.gif.identifier: data]])
        }
        if type.conforms(to: .image) {
            if type == .jpeg || type == .png || type == .heic {
                return .items([[type.identifier: data]])
            }
            var item: [String: Data] = [type.identifier: data]
            if let png = UIImage(data: data)?.pngData() {
                item[UTType.png.identifier] = png
            }
            return .items([item])
        }
        return .fileData(data: data, typeIdentifier: type.identifier, suggestedName: suggestedName)
    }
}
