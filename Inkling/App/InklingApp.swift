import SwiftUI

@main
struct InklingApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var app = AppModel()

    var body: some Scene {
        WindowGroup {
            CanvasScreen()
                .environment(app)
        }
    }
}
