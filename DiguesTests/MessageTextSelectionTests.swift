import Chatmail
import Foundation
import Testing
import UIKit

@testable import Digues

struct MessageTextSelectionLayoutTests {
    private func attributed(_ text: String, size: CGFloat = 17) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: UIFont.systemFont(ofSize: size)])
    }

    @Test func firstWordAndWordAtIndexSelectWholeWords() throws {
        let layout = MessageTextSelection.Layout(attributedText: attributed("Hello Digues world"), width: 240)
        let first = try #require(layout.firstWordRange())
        #expect((layout.attributedText.string as NSString).substring(with: first) == "Hello")

        let second = try #require(layout.wordRange(at: 8))
        #expect((layout.attributedText.string as NSString).substring(with: second) == "Digues")
    }

    @Test func emojiFallbackNeverSplitsSurrogatePair() throws {
        let layout = MessageTextSelection.Layout(attributedText: attributed("🚀✨"), width: 240)
        let range = try #require(layout.wordRange(at: 0))
        #expect(range.length == 2)
        #expect((layout.attributedText.string as NSString).substring(with: range) == "🚀")
    }

    @Test func multiLineSelectionMergesSmallInterLineGapsAndComputesEdges() throws {
        let text = "This is a longer sentence that wraps across multiple lines inside a message bubble."
        let layout = MessageTextSelection.Layout(attributedText: attributed(text), width: 160)
        #expect(layout.lines.count >= 3)

        let full = NSRange(location: 0, length: (text as NSString).length)
        let geometry = try #require(layout.selectionGeometry(for: full))
        #expect(geometry.rects.count == layout.lines.count)
        #expect(geometry.startEdge.y < geometry.endEdge.y)
        #expect(geometry.startEdge.height > 0)
        #expect(geometry.endEdge.height > 0)
    }

    @Test func nearestCharacterClampsAboveAndBelowLines() throws {
        let text = "First line\nSecond line"
        let layout = MessageTextSelection.Layout(attributedText: attributed(text), width: 220)
        #expect(layout.characterIndex(at: CGPoint(x: 10, y: -40), orNearest: false) == nil)
        let topIndex = try #require(layout.characterIndex(at: CGPoint(x: 0, y: -40), orNearest: true))
        #expect(topIndex == 0)

        let bottomIndex = try #require(layout.characterIndex(at: CGPoint(x: 500, y: 500), orNearest: true))
        #expect(bottomIndex == (text as NSString).length)
    }
}

@MainActor
struct MessageTextSelectionMenuTests {
    private func makeMessage(id: Int, text: String) throws -> ChatMessage {
        let data = Data(
            #"""
            {"id":\#(id),"chatId":10,"fromId":12,"text":\#(String(reflecting: text)),"state":10,"timestamp":1,"sortTimestamp":1,
             "receivedTimestamp":1,"sender":{"id":12,"displayName":"Peer","address":"peer@example.org","color":"#876492"},
             "viewType":"Text","dimensionsWidth":0,"dimensionsHeight":0,"isInfo":false,"systemMessageType":"Unknown"}
            """#.utf8)
        return try JSONDecoder().decode(ChatMessage.self, from: data)
    }

    @Test func selectTextRowAppearsOnlyWhenTextBlocksExistAndEntersDistractionFreeSelection() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }

        let message = try makeMessage(id: 91, text: "Copy just one word")
        let source = UIView(frame: CGRect(x: 16, y: 240, width: 200, height: 48))
        host.view.addSubview(source)
        let snapshot = UIGraphicsImageRenderer(size: source.bounds.size).image { source.layer.render(in: $0.cgContext) }

        let attributed = NSAttributedString(
            string: "Copy just one word", attributes: [.font: UIFont.systemFont(ofSize: 17)])
        let block = MessageTextSelection.TextBlock(
            frame: CGRect(x: 12, y: 8, width: 176, height: 24),
            attributedText: attributed,
            lineSpacing: 0)

        let menu = HistoryMessageMenu(
            message: message,
            actions: ChatActions(),
            snapshot: snapshot,
            textBlocks: [block],
            originalFrame: { source.convert(source.bounds, to: window) },
            setExtracted: { source.isHidden = $0 })
        await KeyWindowTestLock.withLock {
            menu.show(over: host)
        }
        menu.view.layoutIfNeeded()

        func buttons(in view: UIView) -> [UIButton] {
            view.subviews.flatMap { ($0 as? UIButton).map { [$0] } ?? buttons(in: $0) }
        }
        let selectTextTitle = String(localized: "Select Text")
        let selectTextButton = try #require(buttons(in: menu.view).first { $0.accessibilityLabel == selectTextTitle })
        #expect(selectTextButton.accessibilityLabel == selectTextTitle)

        // Direct inline selection keeps the menu open in distraction-free mode, and escape cancels selection first.
        menu.beginTextSelection()
        #expect(menu.view.window != nil)
        #expect(menu.accessibilityPerformEscape())
        #expect(menu.view.window != nil)

        await withCheckedContinuation { done in menu.close { done.resume() } }
        #expect(menu.view.window == nil)
    }

    @Test func selectTextSheetUsesMediumForShortTextAndLargeForLongText() throws {
        let shortNav = SelectTextSheetController.makePresentationController(text: "Short message")
        #expect(shortNav.sheetPresentationController?.selectedDetentIdentifier == .medium)
        let shortVC = try #require(shortNav.viewControllers.first as? SelectTextSheetController)
        shortVC.loadViewIfNeeded()
        let textView = try #require(shortVC.view.subviews.compactMap { $0 as? UITextView }.first)
        #expect(!textView.isEditable)
        #expect(textView.isSelectable)
        #expect(textView.dataDetectorTypes.isEmpty)
        #expect(textView.text == "Short message")

        let longText = String(repeating: "Long paragraph content. ", count: 30)
        let longNav = SelectTextSheetController.makePresentationController(text: longText)
        #expect(longNav.sheetPresentationController?.selectedDetentIdentifier == .large)
    }
}
