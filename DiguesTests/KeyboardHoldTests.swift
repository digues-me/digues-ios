import Testing
import UIKit

@testable import Digues

@MainActor
struct KeyboardHoldTests {
    private static let screenBounds = CGRect(x: 0, y: 0, width: 393, height: 852)
    private static let shownFrame = CGRect(x: 0, y: 516, width: 393, height: 336)
    private static let tallerFrame = CGRect(x: 0, y: 471, width: 393, height: 381)
    private static let hiddenFrame = CGRect(x: 0, y: 852, width: 393, height: 336)

    @MainActor private final class TestEnv {
        var active = true
        var window: UIWindow?

        init(active: Bool = true, window: UIWindow? = nil) {
            self.active = active
            self.window = window
        }
    }

    private func makeWindow() throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = Self.screenBounds
        return window
    }

    private func post(_ name: Notification.Name, frame: CGRect? = nil, on center: NotificationCenter) {
        let info: [AnyHashable: Any]? = frame.map { [UIResponder.keyboardFrameEndUserInfoKey: $0] }
        center.post(name: name, object: nil, userInfo: info)
    }

    @Test func keyboardShowWhileInactiveUpdatesPresented() throws {
        let center = NotificationCenter()
        let env = TestEnv(active: true, window: try makeWindow())
        let hold = KeyboardHold(center: center, isActive: { env.active }, window: { env.window })

        post(UIResponder.keyboardWillChangeFrameNotification, frame: Self.hiddenFrame, on: center)
        #expect(!hold.isPresented)

        env.active = false
        post(UIResponder.keyboardWillChangeFrameNotification, frame: Self.shownFrame, on: center)
        #expect(hold.isPresented)
    }

    @Test func keyboardShowDroppedWhileWindowNilReconcilesOnActivation() throws {
        let center = NotificationCenter()
        let window = try makeWindow()
        let env = TestEnv(active: false, window: nil)
        let hold = KeyboardHold(center: center, isActive: { env.active }, window: { env.window })

        post(UIResponder.keyboardWillChangeFrameNotification, frame: Self.shownFrame, on: center)
        #expect(!hold.isPresented)

        env.window = window
        env.active = true
        post(UIApplication.didBecomeActiveNotification, on: center)
        #expect(hold.isPresented)
    }

    @Test func keyboardHideWhileInactivePreservesHoldAndTallerReturnUpdatesHeldRoom() throws {
        let center = NotificationCenter()
        let window = try makeWindow()
        let env = TestEnv(active: true, window: window)
        let hold = KeyboardHold(center: center, isActive: { env.active }, window: { env.window })

        post(UIResponder.keyboardWillChangeFrameNotification, frame: Self.shownFrame, on: center)
        #expect(hold.isPresented)

        post(UIApplication.willResignActiveNotification, on: center)
        let savedHeld = hold.held
        #expect(savedHeld == Self.shownFrame.height - window.safeAreaInsets.bottom)

        env.active = false
        post(UIResponder.keyboardWillChangeFrameNotification, frame: Self.hiddenFrame, on: center)
        #expect(hold.held == savedHeld)
        #expect(hold.isPresented)

        post(UIResponder.keyboardWillChangeFrameNotification, frame: Self.tallerFrame, on: center)
        #expect(hold.held == Self.tallerFrame.height - window.safeAreaInsets.bottom)
        #expect(hold.isPresented)

        env.active = true
        post(UIResponder.keyboardDidShowNotification, frame: Self.tallerFrame, on: center)
        #expect(hold.held == nil)
        #expect(hold.isPresented)
    }

    @Test func mirrorHideWhileInactiveWithoutHoldReconcilesOnActivation() throws {
        let center = NotificationCenter()
        let env = TestEnv(active: true, window: try makeWindow())
        let hold = KeyboardHold(center: center, isActive: { env.active }, window: { env.window })

        post(UIResponder.keyboardWillChangeFrameNotification, frame: Self.shownFrame, on: center)
        #expect(hold.isPresented)

        env.active = false
        post(UIResponder.keyboardWillChangeFrameNotification, frame: Self.hiddenFrame, on: center)
        #expect(hold.isPresented)

        env.active = true
        post(UIApplication.didBecomeActiveNotification, on: center)
        #expect(!hold.isPresented)
    }

    @Test func holdReleasesAndClearsPresentedWhenKeyboardDoesNotReturn() async throws {
        let center = NotificationCenter()
        let env = TestEnv(active: true, window: try makeWindow())
        let (sleepStarted, markSleepStarted) = AsyncStream.makeStream(of: Void.self)
        let (releaseSleep, triggerReleaseSleep) = AsyncStream.makeStream(of: Void.self)
        let hold = KeyboardHold(
            center: center, isActive: { env.active }, window: { env.window },
            sleep: { _ in
                markSleepStarted.yield()
                for await _ in releaseSleep { break }
            })

        post(UIResponder.keyboardWillChangeFrameNotification, frame: Self.shownFrame, on: center)
        post(UIApplication.willResignActiveNotification, on: center)
        env.active = false
        post(UIResponder.keyboardWillChangeFrameNotification, frame: Self.hiddenFrame, on: center)
        env.active = true
        post(UIApplication.didBecomeActiveNotification, on: center)
        #expect(hold.held != nil)

        for await _ in sleepStarted { break }
        triggerReleaseSleep.yield()
        triggerReleaseSleep.finish()
        await Task.yield()
        await Task.yield()
        #expect(hold.held == nil)
        #expect(!hold.isPresented)
    }

    @Test func emptyFrameDoesNotMarkKeyboardPresented() throws {
        let center = NotificationCenter()
        let window = try makeWindow()
        let hold = KeyboardHold(center: center, isActive: { true }, window: { window })

        post(UIResponder.keyboardWillChangeFrameNotification, frame: .zero, on: center)
        #expect(!hold.isPresented)
    }

    @Test func dismissForNavigationKeepsPresentedUntilGlideStarts() async throws {
        let center = NotificationCenter()
        let window = try makeWindow()
        let hold = KeyboardHold(center: center, isActive: { true }, window: { window })

        post(UIResponder.keyboardWillChangeFrameNotification, frame: Self.shownFrame, on: center)
        let expectedRoom = Self.shownFrame.height - window.safeAreaInsets.bottom
        #expect(hold.isPresented)

        // Synchronously before the deferred glide begins, the system keyboard hides without animation.
        // Holding `isPresented == true` avoids a 14pt composer inset jump on frame 1.
        hold.dismissForNavigation()
        post(UIResponder.keyboardWillChangeFrameNotification, frame: Self.hiddenFrame, on: center)
        #expect(hold.held == expectedRoom)
        #expect(hold.isPresented)

        // Once the main queue runs the glide transaction, both `held` and `isPresented` drop together.
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(hold.held == 0 || hold.held == nil)
        #expect(!hold.isPresented)
    }

    @Test func handoverInterruptedByAppSwitchRearmsCloseFallback() async throws {
        let center = NotificationCenter()
        let env = TestEnv(active: true, window: try makeWindow())
        let sleepEntered = AsyncStream<Void>.makeStream()
        let releaseSleep = AsyncStream<Void>.makeStream()
        let hold = KeyboardHold(
            center: center,
            isActive: { env.active },
            window: { env.window },
            sleep: { _ in
                sleepEntered.continuation.yield()
                for await _ in releaseSleep.stream { break }
            })

        // Open sticker panel, then unpin with handover and let keyboardWillChangeFrame start handover.
        hold.pin(true)
        #expect(hold.panelShown)
        hold.pin(false, handover: true)
        post(UIResponder.keyboardWillChangeFrameNotification, frame: Self.shownFrame, on: center)
        #expect(hold.panelShown)
        #expect(hold.held != nil)

        // App switches away before keyboardDidShow arrives (iOS hides keyboard while inactive), then returns active.
        env.active = false
        center.post(name: UIApplication.willResignActiveNotification, object: nil)
        post(UIResponder.keyboardWillChangeFrameNotification, frame: Self.hiddenFrame, on: center)
        env.active = true
        center.post(name: UIApplication.didBecomeActiveNotification, object: nil)

        // Returning active rearms the fallback sleep; once it finishes, the panel closes cleanly.
        var entered = sleepEntered.stream.makeAsyncIterator()
        _ = await entered.next()
        releaseSleep.continuation.yield()
        await Task.yield()
        await Task.yield()
        #expect(!hold.isPresented)
        #expect(hold.held == 0 || hold.held == nil)
    }
}
