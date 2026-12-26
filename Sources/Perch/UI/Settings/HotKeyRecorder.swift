import AppKit
import SwiftUI

/// Click, then press the new shortcut. Esc cancels.
struct HotKeyRecorder<Accessory: View>: View {
    /// Nil when there is no shortcut.
    let combo: KeyCombo?
    /// Called while recording, so the current shortcut can be typed rather than fire.
    let suspend: () -> Void
    let resume: () -> Void
    let save: (KeyCombo) -> Void
    @ViewBuilder let accessory: () -> Accessory

    @State private var isRecording = false
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 6) {
            Button(isRecording ? "Type shortcut" : combo?.displayString ?? "Set Shortcut") {
                isRecording ? stopRecording() : startRecording()
            }
            .frame(minWidth: 110, alignment: .trailing)
            if !isRecording { accessory() }
        }
        .onDisappear { stopRecording() }
    }

    private func startRecording() {
        suspend()
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {
                stopRecording()
            } else if let combo = KeyCombo(event: event) {
                stopRecording(saving: combo)
            } else {
                NSSound.beep()
            }
            return nil
        }
    }

    private func stopRecording(saving combo: KeyCombo? = nil) {
        guard isRecording else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        isRecording = false
        if let combo {
            save(combo)
        } else {
            resume()
        }
    }
}
