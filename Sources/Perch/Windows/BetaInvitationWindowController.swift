import AppKit
import SwiftUI

/// The window behind `BetaInvitation`. Closing it without an answer is a no.
@MainActor
final class BetaInvitationWindowController: NSObject, NSWindowDelegate {
    var onAnswer: ((Bool) -> Void)?
    private var window: NSWindow?
    private var hasAnswered = false

    func show() {
        let hosting = NSHostingController(
            rootView: BetaInvitationView { [weak self] in self?.finish($0) }
        )
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.title = "Beta Tester"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        self.window = window

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func finish(_ isTester: Bool) {
        guard !hasAnswered else { return }
        hasAnswered = true
        onAnswer?(isTester)
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        finish(false)
    }
}

struct BetaInvitationView: View {
    let onAnswer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 8) {
                if let icon = NSApp.applicationIconImage {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 22, height: 22)
                        .accessibilityHidden(true)
                }
                Text("Become a beta tester?")
                    .font(.system(size: 14, weight: .semibold))
            }
            // Return does nothing: the window can appear while someone is typing.
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("No Thanks") { onAnswer(false) }
                    .keyboardShortcut(.cancelAction)
                Button("Become a Tester") { onAnswer(true) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(width: 290)
        .background(.background)
    }
}
