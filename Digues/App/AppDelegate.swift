import BackgroundTasks
import Chatmail
import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    let model = AppModel()

    func application(
        _ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        AppAudioSession.configureAmbient()
        ScreenshotBlockingManager.shared.start()
        AppModel.registerNotificationCategories()
        // Older versions scheduled a refresh and subscribed to silent pushes.
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: "dev.ondori.Digues.refresh")
        registerICloudBackupTask()
        return true
    }

    private func registerICloudBackupTask() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: ICloudProfile.backgroundTaskIdentifier, using: .main) {
            [weak self] task in
            guard let processingTask = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            self?.handleICloudBackupTask(processingTask)
        }
    }

    private func handleICloudBackupTask(_ task: BGProcessingTask) {
        // Schedule the next run up front so a system termination still leaves the cadence intact.
        Self.scheduleICloudBackupTask(hasOptedInProfiles: !ICloudProfile.all().isEmpty)
        let model = self.model
        var completed = false
        let finish: @MainActor (Bool) -> Void = { success in
            guard !completed else { return }
            completed = true
            task.setTaskCompleted(success: success)
        }
        let work = Task { @MainActor in
            await model.start()
            await model.refreshICloudBackupsIfNeeded(allowBackground: true)
            Self.scheduleICloudBackupTask(hasOptedInProfiles: !ICloudProfile.all().isEmpty)
            finish(!Task.isCancelled)
        }
        task.expirationHandler = { @Sendable in
            Task { @MainActor in
                work.cancel()
                finish(false)
            }
        }
    }

    static func scheduleICloudBackupTask(hasOptedInProfiles: Bool) {
        guard hasOptedInProfiles else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: ICloudProfile.backgroundTaskIdentifier)
            return
        }
        let request = BGProcessingTaskRequest(identifier: ICloudProfile.backgroundTaskIdentifier)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = true
        request.earliestBeginDate = Date(timeIntervalSinceNow: 24 * 60 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    private static let pushTokenQueue = DispatchQueue(label: "dev.ondori.Digues.pushToken", qos: .utility)
    private var pushTokenGeneration = 0

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        guard model.notificationsAuthorized, NotificationPreferences.isEnabled(), let session = model.session else {
            return
        }
        let previous = UserDefaults.standard.string(forKey: "pushToken")
        guard let token = try? PushToken.webPush(apnsToken: deviceToken) else { return }
        let reenabled = PushToken.needsRelayReconnect
        let needsReconnect = token != previous || reenabled
        pushTokenGeneration += 1
        let generation = pushTokenGeneration
        // dc_accounts_set_push_device_token blocks on the Rust runtime; serialize it off both main and Swift's pool.
        Task { [weak self, model] in
            await Self.applyPushDeviceToken(token, on: session)
            guard let self, generation == self.pushTokenGeneration,
                model.notificationsAuthorized, NotificationPreferences.isEnabled()
            else { return }
            await PushToken.syncDirectRelayTokens(
                client: session.client, token: token, authorized: model.notificationsAuthorized)
            guard generation == self.pushTokenGeneration else { return }
            // Reconnect profiles when the token changed or push was re-enabled so IMAP relays resend the token.
            if needsReconnect, model.isIORunning, UIApplication.shared.applicationState != .background {
                if reenabled { PushToken.needsRelayReconnect = false }
                if let ids = try? await session.client.getAllAccountIds() {
                    for id in ids where (try? await session.client.isConfigured(accountId: id)) == true {
                        model.reconnect(accountId: id)
                    }
                } else {
                    try? await session.client.maybeNetwork()
                }
            }
        }
    }

    private static func applyPushDeviceToken(_ token: String, on session: CoreSession) async {
        await withCheckedContinuation { continuation in
            pushTokenQueue.async {
                session.setPushDeviceToken(token)
                continuation.resume()
            }
        }
    }
}
