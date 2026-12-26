import SwiftUI

/// When the shelf appears, how it moves, and when it stays open.
struct BehaviorSettingsPane: View {
    @ObservedObject var themeStore: ThemeStore
    @ObservedObject var shelfHotKey: ShelfHotKey

    @AppStorage(PerchSettings.revealOnHover) private var revealOnHover = true
    @AppStorage(PerchSettings.revealOnRest) private var revealOnRest = true
    @AppStorage(PerchSettings.peekOnHover) private var peekOnHover = false
    @AppStorage(PerchSettings.revealOnDragStart) private var revealOnDragStart = true
    @AppStorage(PerchSettings.shelveOnEdgeTouch) private var shelveOnEdgeTouch = true
    @AppStorage(PerchSettings.keepEmptyShelf) private var keepEmptyShelf = true
    @AppStorage(PerchSettings.tripleClickToHide) private var tripleClickToHide = true

    var body: some View {
        Form {
            Section(ShelfPresencePicker.question) {
                ShelfPresencePicker(selection: presence, hotKey: shelfHotKey.combo)
            }

            Section("Show the shelf") {
                Toggle(isOn: $revealOnHover) {
                    Text("When the pointer touches an edge")
                    Text("When off, hold ⌃ Control at the edge.")
                }
                Toggle(isOn: $revealOnRest) {
                    Text("When the pointer rests at an edge")
                    Text("Takes 1.5 seconds.")
                }
                .disabled(revealOnHover)
                Toggle(isOn: $peekOnHover) {
                    Text("Fade in first")
                    Text("Clicks pass through until the pointer rests on the shelf.")
                }
                .disabled(!revealOnHover)
                Toggle("When dragging files", isOn: $revealOnDragStart)
                Toggle(isOn: $themeStore.showsEdgeTab) {
                    Text("Edge reminder during long drags")
                    Text("Appears after five seconds of dragging.")
                }
                LabeledContent {
                    HotKeyRecorder(
                        combo: shelfHotKey.combo,
                        suspend: shelfHotKey.unregister,
                        resume: shelfHotKey.register,
                        save: shelfHotKey.set
                    ) {
                        if shelfHotKey.combo != nil {
                            Button("Turn Off") { shelfHotKey.set(nil) }
                        }
                    }
                } label: {
                    Text("Shortcut")
                    Text(shelfHotKey.errorMessage ?? "Press it again to hide the shelf.")
                }
            }

            Section {
                Toggle(isOn: $themeStore.showsGrabHandle) {
                    Text("Show a handle for moving the shelf")
                    Text("When off, hold ⌃ Control and drag the shelf.")
                }
                Toggle(isOn: $shelveOnEdgeTouch) {
                    Text("Hold at the edge to tuck away")
                    Text("Touch the edge again to bring it back.")
                }
                Toggle(isOn: $tripleClickToHide) {
                    Text("Triple-click to hide")
                    Text("Double-click Quick Look waits a moment in case a third click follows.")
                }
                Toggle("Keep a floating shelf open when empty", isOn: $keepEmptyShelf)
            }
        }
        .formStyle(.grouped)
    }

    private var presence: Binding<ShelfPresence?> {
        Binding(
            get: {
                ShelfPresence(.init(
                    opensOnTouch: revealOnHover, opensOnRest: revealOnRest, remindsOnLongDrags: themeStore.showsEdgeTab
                ))
            },
            set: { $0?.apply(to: themeStore) }
        )
    }
}
