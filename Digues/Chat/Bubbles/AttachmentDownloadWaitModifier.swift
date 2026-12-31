import SwiftUI

private struct AttachmentDownloadWaitTaskID: Equatable {
    let accountId: Int
    let messageId: Int
}

private struct AttachmentDownloadWaitModifier: ViewModifier {
    let accountId: Int
    let messageId: Int
    let isDownloading: Bool
    @Binding var isWaiting: Bool

    func body(content: Content) -> some View {
        content
            .onChange(of: isDownloading) { wasDownloading, nowDownloading in
                if wasDownloading, !nowDownloading {
                    AttachmentDownloadWait.shared.clear(accountId: accountId, messageId: messageId)
                    isWaiting = false
                }
            }
            .background {
                if isDownloading {
                    Color.clear.task(id: AttachmentDownloadWaitTaskID(accountId: accountId, messageId: messageId)) {
                        let remaining = AttachmentDownloadWait.shared.remaining(
                            accountId: accountId, messageId: messageId)
                        if remaining <= .zero {
                            isWaiting = true
                            return
                        }
                        isWaiting = false
                        do { try await Task.sleep(for: remaining) } catch { return }
                        isWaiting = true
                    }
                }
            }
    }
}

extension View {
    func trackAttachmentDownloadWait(
        accountId: Int,
        messageId: Int,
        isDownloading: Bool,
        isWaiting: Binding<Bool>
    ) -> some View {
        modifier(
            AttachmentDownloadWaitModifier(
                accountId: accountId, messageId: messageId, isDownloading: isDownloading, isWaiting: isWaiting))
    }
}
