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

    @Test(arguments: [
        ("clip.mov", " [Video – 4 MiB]", 0, nil as Int?, "Video"),
        ("clip.mp4", " [Video – 4 MiB]", 0, nil as Int?, "Video"),
        ("anim.gif", " [GIF – 4 MiB]", 400, nil as Int?, "Gif"),
        ("vector.svg", " [vector.svg – 4 MiB]", 400, nil as Int?, "File"),
        ("photo.heic", " [Image – 4 MiB]", 0, nil as Int?, "Image"),
        ("sticker.webp", " [Image – 4 MiB]", 0, nil as Int?, "Image"),
        ("photo.jpg", " [photo.jpg – 4 MiB]", 0, nil as Int?, "File"),
        ("clip.mov", " [clip.mov – 4 MiB]", 0, nil as Int?, "File"),
        ("report.pdf", " [report.pdf – 4 MiB]", 0, nil as Int?, "File"),
        ("app.xdc", " [app.xdc – 4 MiB]", 0, nil as Int?, "File"),
    ])
    func extensionPredictsFinalViewTypeBeforeDownload(
        fileName: String, text: String, width: Int, duration: Int?, expected: String
    ) throws {
        let shown = try message(
            text: text, state: "Available", width: width, duration: duration, fileName: fileName
        ).showingPendingAttachment()
        #expect(shown.viewType == expected)
    }

    @Test func pendingVideoJoinsAlbumBeforeAndAfterDownloadWithoutRowChange() throws {
        let imageJSON = """
            {"id":10,"chatId":10,"fromId":1,"text":"","state":20,
             "timestamp":1000,"sortTimestamp":1000,"receivedTimestamp":1000,
             "sender":{"id":1,"displayName":"Me","address":"me@example.org","color":"#876492"},
             "viewType":"Image","dimensionsWidth":800,"dimensionsHeight":600,"isInfo":false,
             "systemMessageType":"Unknown","fileBytes":500000,"downloadState":"Done"}
            """
        let image = try JSONDecoder().decode(ChatMessage.self, from: Data(imageJSON.utf8))
        let pendingVideoJSON = """
            {"id":11,"chatId":10,"fromId":1,"text":" [Video – 5 MiB]","state":20,
             "timestamp":1002,"sortTimestamp":1002,"receivedTimestamp":1002,
             "sender":{"id":1,"displayName":"Me","address":"me@example.org","color":"#876492"},
             "viewType":"Text","dimensionsWidth":0,"dimensionsHeight":0,"isInfo":false,
             "systemMessageType":"Unknown","fileBytes":5000000,"downloadState":"Available","fileName":"clip.mov"}
            """
        let pendingVideo = try JSONDecoder().decode(ChatMessage.self, from: Data(pendingVideoJSON.utf8))
            .showingPendingAttachment()
        let downloadedVideoJSON = """
            {"id":11,"chatId":10,"fromId":1,"text":"","state":20,
             "timestamp":1002,"sortTimestamp":1002,"receivedTimestamp":1002,
             "sender":{"id":1,"displayName":"Me","address":"me@example.org","color":"#876492"},
             "viewType":"Video","dimensionsWidth":1280,"dimensionsHeight":720,"duration":5000,"isInfo":false,
             "systemMessageType":"Unknown","fileBytes":5000000,"downloadState":"Done","fileName":"clip.mov"}
            """
        let downloadedVideo = try JSONDecoder().decode(ChatMessage.self, from: Data(downloadedVideoJSON.utf8))

        let before = HistoryItem.build([image, pendingVideo], isGroup: false)
        let after = HistoryItem.build([image, downloadedVideo], isGroup: false)
        #expect(before.map(\.id) == after.map(\.id))
        #expect(before.count == 2)  // date separator + 1 album row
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
