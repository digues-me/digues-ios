import Chatmail
import Foundation
import Testing

@testable import Digues

struct PendingAttachmentTests {
    private func message(
        text: String, state: String, width: Int = 0, duration: Int? = nil, fileBytes: Int = 1_153_433,
        fileName: String? = nil, outgoing: Bool = false
    ) throws -> ChatMessage {
        let encodedText = String(decoding: try JSONEncoder().encode(text), as: UTF8.self)
        let encodedFileName =
            try fileName.map {
                ",\"fileName\":\(String(decoding: try JSONEncoder().encode($0), as: UTF8.self))"
            } ?? ""
        let json = """
            {"id":1,"chatId":10,"fromId":\(outgoing ? 1 : 12),"text":\(encodedText),"state":\(outgoing ? 20 : 10),
             "timestamp":1,"sortTimestamp":1,"receivedTimestamp":1,
             "sender":{"id":\(outgoing ? 1 : 12),"displayName":"Test","address":"peer@example.org","color":"#876492"},
             "viewType":"Text","dimensionsWidth":\(width),"dimensionsHeight":\(width),"isInfo":false,
             "systemMessageType":"Unknown","fileBytes":\(fileBytes),"downloadState":"\(state)"\(encodedFileName)\(duration.map { ",\"duration\":\($0)" } ?? "")}
            """
        return try JSONDecoder().decode(ChatMessage.self, from: Data(json.utf8))
    }

    @Test func placeholderBecomesThePhotoItAnnounces() throws {
        let shown = try message(text: " [Image – 1.10 MiB]", state: "Available", width: 800).showingPendingAttachment()
        #expect(shown.viewType == "Image")
        #expect(shown.text.isEmpty)
        #expect(BubbleContentKind(shown) == .media)
    }

    @Test func captionStaysAndVideoAndFileAreToldApart() throws {
        let video = try message(text: "look [Video – 3 MiB]", state: "InProgress", width: 640, duration: 5000)
            .showingPendingAttachment()
        #expect(video.viewType == "Video")
        #expect(video.text == "look")
        let file = try message(text: " [report.pdf – 2 MiB]", state: "Failure").showingPendingAttachment()
        #expect(file.viewType == "File")
    }

    @Test func downloadedMessagesStayAsTheyAre() throws {
        let done = try message(text: "plain [not – a placeholder]", state: "Done")
        #expect(done.showingPendingAttachment() == done)
    }

    @Test(arguments: [
        (" [Mini App – 247 KiB]", "Available", 253_000, "Bot Avatar" as String?, false, true),
        ("[Mini App – 247 KiB]", "InProgress", 253_000, "Bot Avatar" as String?, false, true),
        (" [Mini App – 247 KiB]", "Failure", 253_000, "Bot Avatar" as String?, false, true),
        (" [Mini App – 247 KiB]", "Failure", 253_000, "Chess" as String?, false, false),
        ("", "Available", 253_000, "mascot.avatar.xdc" as String?, false, true),
        ("Play this [Mini App – 247 KiB]", "Available", 253_000, "Game" as String?, false, false),
        (" [Image – 247 KiB]", "Available", 253_000, "photo.jpg" as String?, false, false),
        (" [Mini App – 2 MiB]", "Available", 2_000_000, "Bot Avatar" as String?, false, true),
        (" [Mini App – 9 MiB]", "Available", 9_000_000, "Bot Avatar" as String?, false, false),
        (" [Mini App – 2 MiB]", "Available", 2_000_000, "Game" as String?, false, false),
        (" [Mini App – 247 KiB]", "Available", 253_000, "Bot Avatar" as String?, true, false),
        (" [Mini App – 247 KiB]", "Done", 253_000, "Bot Avatar" as String?, false, false),
    ])
    func pendingWebxdcPreMessageDetection(
        text: String, state: String, fileBytes: Int, fileName: String?, outgoing: Bool, expected: Bool
    ) throws {
        let msg = try message(
            text: text, state: state, fileBytes: fileBytes, fileName: fileName, outgoing: outgoing)
        #expect(msg.isPendingWebxdcPreMessage == expected)
    }
}
