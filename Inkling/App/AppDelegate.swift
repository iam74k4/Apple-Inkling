import CloudKit
import UIKit
import UserNotifications

/// iCloud の招待の受け入れ（要件 T-27）と、変更の知らせ・中継の知らせのためのデリゲート。
/// SwiftUI のままでは招待のリンクやプッシュのトークンを受け取れないので、デリゲートを差し込む。
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        guard !AppEnvironment.isRunningTests else { return true }
        UNUserNotificationCenter.current().delegate = self
        // CKSyncEngine が iCloud の変更の知らせ（黙って届くプッシュ）を受け取れるように登録する。
        // 中継の知らせ（通知とアプリを起こすプッシュ）も、このトークンに届く（要件 T-31）。
        application.registerForRemoteNotifications()
        Task {
            await CloudSync.shared.start()
            // 中継の鍵を用意し、その ID を Device の記録に載せて相手に渡す（要件 T-3・T-15）。
            await CloudSync.shared.setRelayKey(await RelayClient.shared.prepare())
            await NotificationPermission.refreshAlerts()
        }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { await RelayClient.shared.setDeviceToken(deviceToken) }
    }

    /// 中継がアプリを起こすプッシュ（取り消し・解除、通知を切っている人への投函。要件 T-7・F-4）。
    /// iCloud から取り直して、綴りとウィジェットの写しを直す。iCloud の知らせは CKSyncEngine が受け取るので、ここでは触らない。
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        guard RelayNote(userInfo: userInfo) != nil else { return .noData }
        await CloudSync.shared.start()
        await CloudSync.shared.refresh()
        return .newData
    }

    // MARK: 通知（要件 T-29・F-20）

    /// アプリを開いている間に届いた知らせは、通知を出さずに、すぐ取りに行って画面を変える（要件 T-29・R-1）。
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        guard RelayNote(userInfo: notification.request.content.userInfo) != nil else { return [.banner, .list, .sound] }
        await CloudSync.shared.refresh()
        return []
    }

    /// 通知を押したら、その一枚を描いた順に見せる（ウィジェットを押したときと同じ。要件 F-20）。
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let note = RelayNote(userInfo: response.notification.request.content.userInfo) else { return }
        await CloudSync.shared.refresh()
        if let url = note.openURL {
            await MainActor.run { NotificationRouter.open(url) }
        }
    }

    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}

final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    /// アプリが閉じていたときに、招待のリンクから起きた場合。
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        if let metadata = connectionOptions.cloudKitShareMetadata {
            ShareInbox.receive(metadata)
        }
    }

    /// アプリが動いている間に、招待のリンクを開いた場合。
    func windowScene(_ windowScene: UIWindowScene, userDidAcceptCloudKitShareWith cloudKitShareMetadata: CKShare.Metadata) {
        ShareInbox.receive(cloudKitShareMetadata)
    }
}

/// 受け取った招待を CloudSync に渡す。うまくいかなかった理由は CloudSync が持ち、画面に出す。
enum ShareInbox {
    static func receive(_ metadata: CKShare.Metadata) {
        Task {
            try? await CloudSync.shared.accept(metadata)
        }
    }
}

/// 押した通知の一枚を、描く画面に渡す。通知から起きた直後は画面がまだ無いことがあるので、置いておく。
@MainActor
enum NotificationRouter {
    static let didRequestOpen = Notification.Name("InklingOpenDoodle")
    private(set) static var pending: URL?

    static func open(_ url: URL) {
        pending = url
        NotificationCenter.default.post(name: didRequestOpen, object: nil)
    }

    /// 画面が受け取ったら消す。
    static func take() -> URL? {
        defer { pending = nil }
        return pending
    }
}

/// 通知の許可（要件 F-4）。相手とつながったときに一度だけ聞く。
enum NotificationPermission {
    /// 設定の「通知」の切り替え（既定はオン）。中継に渡す値（RelayClient.alertsKey）は、これと iOS の許可を合わせたもの。
    static let isOnKey = "notificationsOn"

    static var isOn: Bool {
        UserDefaults.standard.object(forKey: isOnKey) as? Bool ?? true
    }

    /// まだ聞いていなければ、通知を出してよいかを聞く。中継を使わないビルドでは聞かない（届く知らせが無いため）。
    static func requestIfNeeded() async {
        guard RelayConfig.baseURL != nil else { return }
        let center = UNUserNotificationCenter.current()
        if await center.notificationSettings().authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        }
        await refreshAlerts()
    }

    /// iOS で許可されていて、設定でもオンのときだけ、中継に通知を頼む。
    /// 許可が無いのに通知を頼むと、通知もアプリを起こすプッシュも届かず、ウィジェットの写しも直らないため。
    static func refreshAlerts() async {
        await RelayClient.shared.setAlerts(await isAllowed() && isOn)
    }

    static func isAllowed() async -> Bool {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        return status == .authorized || status == .provisional || status == .ephemeral
    }
}

enum AppEnvironment {
    /// テストのときは iCloud に触らない。
    static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
}
