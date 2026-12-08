import AppKit
import RecallAppCore
import RecallKit
import SwiftUI

@main
struct RecallAppVerifierApp: App {
    @NSApplicationDelegateAdaptor(RecallAppVerifierDelegate.self) private var delegate

    var body: some Scene {
        Window("RecallAppVerifier", id: "verifier") {
            Color.clear
        }
    }
}

@MainActor
final class RecallAppVerifierDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.set("zh-Hans", forKey: RecallLocalization.languageKey)
        Task { @MainActor in
            do {
                try await RecallLayoutPreviews.run()
                exit(0)
            } catch {
                print("FAIL: layout previews: \(error)")
                exit(1)
            }
        }
    }
}
