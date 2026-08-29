import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct OTPFerryApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var vault = Vault()

    var body: some Scene {
        WindowGroup("OTP Ferry") {
            ContentView()
                .environmentObject(vault)
        }
        .defaultSize(width: 1200, height: 840)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .pasteboard) {
                Button("Read QR or URI from Clipboard") { vault.ingestPasteboard() }
                    .keyboardShortcut("v", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .help) {
                Link("Bitwarden CLI documentation",
                     destination: URL(string: "https://bitwarden.com/help/cli/")!)
                Link("Apple Passwords import format",
                     destination: URL(string: "https://support.apple.com/guide/passwords/welcome/mac")!)
            }
        }
    }
}
