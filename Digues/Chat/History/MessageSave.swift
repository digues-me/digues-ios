import Chatmail
import Foundation
import Photos
import UIKit
import UniformTypeIdentifiers

/// Saves downloaded message attachments to the Photo Library or exports them to the Files picker.
enum MessageSave {
    enum Destination: Equatable {
        case photos
        case files
    }

    enum PhotosOutcome: Equatable {
        case saved
        case permissionDenied
        case failed
    }

    /// Photos for still images, GIFs, and videos; Files for all other downloadable attachments.
    nonisolated static func destination(for message: ChatMessage) -> Destination {
        switch message.viewType {
        case "Image", "Gif", "Video": .photos
        default: .files
        }
    }

    /// Saves a photo, GIF, or video message to the user's Photo Library.
    @MainActor static func saveToPhotos(_ message: ChatMessage) async -> PhotosOutcome {
        guard MessageCopy.canCopyFile(message), let path = message.file else { return .failed }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { return .permissionDenied }

        let sourceURL = URL(filePath: path)
        let type = MessageCopy.resolveUTType(for: message, fileURL: sourceURL)
        let isVideo = message.viewType == "Video" || type.conforms(to: .movie)
        guard let prepared = await prepareExportCopy(from: sourceURL, fileName: message.fileName, type: type) else {
            return .failed
        }
        defer { try? FileManager.default.removeItem(at: prepared.folder) }

        do {
            try await performPhotoLibrarySave(fileURL: prepared.url, isVideo: isVideo)
            return .saved
        } catch {
            // Surface failure via the return value so the caller shows the error toast.
            return .failed
        }
    }

    /// Runs `PHPhotoLibrary.performChanges` off `@MainActor` because PhotoKit invokes the change block on its own queue.
    @concurrent private static func performPhotoLibrarySave(fileURL: URL, isVideo: Bool) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            if isVideo {
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: fileURL)
            } else {
                PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: fileURL)
            }
        }
    }

    /// Copies the attachment under its display filename and opens the system Files export picker.
    @MainActor static func saveToFiles(_ message: ChatMessage) async -> Bool {
        guard MessageCopy.canCopyFile(message), let path = message.file else { return false }
        let sourceURL = URL(filePath: path)
        let type = MessageCopy.resolveUTType(for: message, fileURL: sourceURL)
        guard let prepared = await prepareExportCopy(from: sourceURL, fileName: message.fileName, type: type),
            let presenter = UIApplication.shared.topViewController
        else { return false }

        let picker = ExportDocumentPicker(forExporting: [prepared.url], asCopy: true)
        let cleanup = ExportCleanupDelegate(folder: prepared.folder)
        picker.onCleanup = { [weak picker] in
            guard let picker else { return }
            cleanup.cleanup(picker)
        }
        picker.delegate = cleanup
        ExportCleanupDelegate.retain(cleanup, for: picker)
        presenter.present(picker, animated: true)
        return true
    }

    private struct PreparedExport: Sendable {
        let folder: URL
        let url: URL
    }

    @concurrent private static func prepareExportCopy(
        from sourceURL: URL, fileName: String?, type: UTType
    ) async -> PreparedExport? {
        guard FileManager.default.fileExists(atPath: sourceURL.path) else { return nil }
        let rawName = (fileName?.isEmpty == false ? fileName : nil) ?? sourceURL.lastPathComponent
        var safeName = (rawName as NSString).lastPathComponent
        if [".", "..", "", "/"].contains(safeName) { safeName = "file" }
        if URL(filePath: safeName).pathExtension.isEmpty {
            let ext =
                !sourceURL.pathExtension.isEmpty
                ? sourceURL.pathExtension
                : (type.preferredFilenameExtension ?? "bin")
            safeName += "." + ext
        }
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "digues-export-\(UUID().uuidString)", directoryHint: .isDirectory)
        let destination = folder.appending(path: safeName)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: sourceURL, to: destination)
            return PreparedExport(folder: folder, url: destination)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
    }
}

/// Ensures the temporary export copy is removed even if the picker is dismissed programmatically.
@MainActor private final class ExportDocumentPicker: UIDocumentPickerViewController {
    var onCleanup: (() -> Void)?

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || isMovingFromParent {
            onCleanup?()
        }
    }
}

/// Cleans up the temporary export copy once the Files picker finishes, cancels, or disappears.
@MainActor private final class ExportCleanupDelegate: NSObject, UIDocumentPickerDelegate {
    private static var active: [ObjectIdentifier: ExportCleanupDelegate] = [:]
    private let folder: URL
    private var cleaned = false

    init(folder: URL) {
        self.folder = folder
    }

    static func retain(_ delegate: ExportCleanupDelegate, for picker: UIDocumentPickerViewController) {
        active[ObjectIdentifier(picker)] = delegate
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        cleanup(controller)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        cleanup(controller)
    }

    func cleanup(_ controller: UIDocumentPickerViewController) {
        guard !cleaned else { return }
        cleaned = true
        try? FileManager.default.removeItem(at: folder)
        Self.active.removeValue(forKey: ObjectIdentifier(controller))
    }
}
