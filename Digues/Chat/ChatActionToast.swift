import SwiftUI

/// Short confirmation shown above the composer after copying or saving a message.
struct ChatActionToast: Equatable, Identifiable {
    enum Kind: Equatable {
        case copiedText
        case copiedImage
        case copiedFile
        case savedToPhotos
        case photosAccessDenied
        case saveFailed
    }

    let id = UUID()
    let kind: Kind

    var message: LocalizedStringKey {
        switch kind {
        case .copiedText: "Copied"
        case .copiedImage: "Image Copied"
        case .copiedFile: "File Copied"
        case .savedToPhotos: "Saved to Photos"
        case .photosAccessDenied: "Allow Photos access in Settings to save media."
        case .saveFailed: "Couldn't Save"
        }
    }

    var announcement: String {
        switch kind {
        case .copiedText: String(localized: "Copied")
        case .copiedImage: String(localized: "Image Copied")
        case .copiedFile: String(localized: "File Copied")
        case .savedToPhotos: String(localized: "Saved to Photos")
        case .photosAccessDenied: String(localized: "Allow Photos access in Settings to save media.")
        case .saveFailed: String(localized: "Couldn't Save")
        }
    }

    var iconName: String {
        switch kind {
        case .copiedText, .copiedFile: "doc.on.doc.fill"
        case .copiedImage: "photo.on.rectangle.angled"
        case .savedToPhotos: "checkmark.circle.fill"
        case .photosAccessDenied, .saveFailed: "exclamationmark.circle.fill"
        }
    }
}

/// Glass toast for copy and save confirmations; tap dismisses it.
struct ChatActionToastView: View {
    let toast: ChatActionToast
    let onDismiss: () -> Void

    var body: some View {
        ToastView(message: Text(toast.message), lineLimit: 2) {
            Image(systemName: toast.iconName)
                .font(.system(size: 20, weight: .medium))
                .frame(width: 28, height: 28)
        }
        .padding(.horizontal, DiguesMetrics.Navigation.horizontalInset)
        .padding(.bottom, 8)
        .contentShape(Rectangle())
        .onTapGesture(perform: onDismiss)
        .accessibilityHidden(true)
    }
}
