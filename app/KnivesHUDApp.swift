import SwiftUI
import UIKit

@main
struct KnivesHUDApp: App {
    @UIApplicationDelegateAdaptor(KnivesHUDAppDelegate.self)
    private var appDelegate
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .onChange(of: scenePhase) { phase in
                    model.handleScenePhase(phase)
                }
        }
    }
}

final class KnivesHUDAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions:
            [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        return true
    }

    func applicationWillTerminate(_ application: UIApplication) {
        // Best-effort synchronous cleanup. The normal path restores kernel
        // state when the scene moves to the background.
        if HudExploitReady() {
            _ = HudStopExploit { line in
                HudLogWrite(line)
            }
        }
    }
}
