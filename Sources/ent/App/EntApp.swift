import AppKit
import SwiftUI

@main
struct EntApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("ent", id: "ent") {
            EditorScreen(controller: appDelegate.controller)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        // 90 columns × 40 lines in the saved font; Window → Default Window Size (⌥⌘0) goes back to it.
        .defaultSize(appDelegate.controller.defaultWindowSize)
        .commands {
            EntCommands(controller: appDelegate.controller)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let controller = EntController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if SELFTEST
        SelfTest.startIfRequested(controller: controller)
        #endif
    }

    /// Files from Finder or the `ent` command go into the buffer.
    func application(_ application: NSApplication, open urls: [URL]) {
        controller.open(urls)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        controller.focus()
    }

    func applicationWillResignActive(_ notification: Notification) {
        controller.flush()
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.flush(waitForDisk: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

/// The single window: the buffer and the "…" button over its top right corner.
struct EditorScreen: View {
    let controller: EntController

    var body: some View {
        EditorView(controller: controller)
            .ignoresSafeArea()
            .overlay(alignment: .topTrailing) {
                MenuButton(controller: controller)
                    .padding(.top, EntController.menuButtonInset.height)
                    .padding(.trailing, EntController.menuButtonInset.width)
                    .ignoresSafeArea()
            }
            .frame(minWidth: 280, minHeight: 240)
    }
}

/// The round glass "…" button. It opens the action menu and never takes focus from the text.
struct MenuButton: View {
    let controller: EntController

    var body: some View {
        Button {
            controller.showActionMenu()
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .semibold))
                .frame(width: EntController.menuButtonSize, height: EntController.menuButtonSize)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .glassEffect(.regular.interactive(), in: .circle)
        .help("Share, Save, Font, Undo, Clear")
        .accessibilityLabel("Actions")
    }
}

struct EditorView: NSViewRepresentable {
    let controller: EntController

    func makeNSView(context: Context) -> NSScrollView {
        controller.makeEditor()
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {}
}
