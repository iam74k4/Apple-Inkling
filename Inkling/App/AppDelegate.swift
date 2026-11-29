import CloudKit
import UIKit

/// iCloud の招待の受け入れ（要件 T-27）と、変更の知らせの登録のためのデリゲート。
/// SwiftUI のままでは招待のリンクを受け取れないので、シーンのデリゲートを差し込む。
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        guard !AppEnvironment.isRunningTests else { return true }
        // CKSyncEngine が iCloud の変更の知らせ（黙って届くプッシュ）を受け取れるように登録する。
        application.registerForRemoteNotifications()
        Task { await CloudSync.shared.start() }
        return true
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

enum AppEnvironment {
    /// テストのときは iCloud に触らない。
    static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
}
