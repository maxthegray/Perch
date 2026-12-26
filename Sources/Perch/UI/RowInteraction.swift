import AppKit
import Combine
import CoreGraphics
import Foundation

struct TransformPlaceholder: Identifiable, Equatable {
    enum State: Equatable {
        case pending
        case failed(String)
    }

    let id: UUID
    let sourceItemID: UUID
    let title: String
    let replacesSource: Bool
    var state: State

    init(
        id: UUID,
        sourceItemID: UUID,
        title: String,
        replacesSource: Bool = false,
        state: State
    ) {
        self.id = id
        self.sourceItemID = sourceItemID
        self.title = title
        self.replacesSource = replacesSource
        self.state = state
    }

    var isPendingReplacement: Bool {
        guard replacesSource else { return false }
        if case .pending = state { return true }
        return false
    }
}

enum ShelfDisplayEntryID: Hashable {
    case item(UUID)
    case transform(UUID)
}

enum ShelfDisplayEntry: Identifiable {
    case item(StoredItem)
    case transform(TransformPlaceholder)

    var id: ShelfDisplayEntryID {
        switch self {
        case let .item(item): return .item(item.id)
        case let .transform(placeholder):
            return placeholder.isPendingReplacement
                ? .item(placeholder.sourceItemID)
                : .transform(placeholder.id)
        }
    }
}

/// Which row the pointer is currently over. Updated by `ShelfHostView`'s AppKit
/// mouse-tracking (the SwiftUI content never receives mouse events, since the host
/// view intercepts hit-testing) and observed by the SwiftUI rows to show the hover
/// highlight + delete button.
@MainActor
final class RowInteractionState: ObservableObject {
    @Published var hoveredItemID: UUID?
    /// The recent-arrival ghost row under the pointer (its offer id), or nil.
    @Published var hoveredArrivalID: String?
    /// Rows selected for a multi-item action.
    @Published private(set) var selectedItemIDs: Set<UUID> = []
    private var selectionPolicy = ShelfSelectionPolicy<UUID>()

    /// An action on a selected row applies to the whole selection.
    func itemIDs(actedOnFrom itemID: UUID) -> Set<UUID> {
        selectedItemIDs.contains(itemID) ? selectedItemIDs : [itemID]
    }

    /// Items currently being dragged to reorder (lifted styling).
    @Published var draggingItemIDs: Set<UUID> = []

    /// The item mid-delete: its row does a quick affirmative pop (slight scale-up) before
    /// shrinking away. Set for ~110ms between the click and the actual removal.
    @Published var deletingItemIDs: Set<UUID> = []

    /// Items participating in a move-mode system drag. Their source rows remain in place
    /// with lifted styling until the drop resolves, avoiding an empty-card flash.
    @Published var vendingItemIDs: Set<UUID> = []
    /// The row whose title is covered by the inline rename field.
    @Published var renamingItemID: UUID?
    /// "Triple-click to put away", shown on an empty shelf that has been out a while.
    @Published var showsPutAwayTip = false
    /// Clicks so far toward a triple-click on an empty shelf (0 when not counting).
    @Published var putAwayClicks = 0
    /// Keeps the hint up for a moment after the count resets, so the dots visibly empty.
    @Published var putAwayCounterVisible = false
    /// Transform rows are presentation-only and never enter ItemStore or index.json.
    @Published private(set) var transformPlaceholders: [TransformPlaceholder] = []
    @Published private(set) var transformResultDetails: [UUID: String] = [:]
    private var transformResultClearTasks: [UUID: Task<Void, Never>] = [:]
    /// While a reorder drag is in progress, the live previewed ordering the rows should
    /// render in. Nil when not reordering (rows follow the store's order).
    @Published var previewOrder: [StoredItem]?

    /// True while a system drag is in flight, so the empty drop target can grow into a
    /// larger, easier-to-hit box.
    @Published var isDropTarget = false

    /// True only while a drag is actually hovering over the shelf's drop area (not merely
    /// somewhere on screen). Drives the accent drop-target outline, so it appears the
    /// moment the item is over the shelf and disappears crisply on release.
    @Published var isDragOverShelf = false

    /// True while the pointer is over the card's grab handle (or a handle drag is in
    /// flight), so the grabber brightens to advertise that it moves the whole card.
    @Published var isGrabberHovered = false

    /// True while the pointer is anywhere over the card. A movable card keeps a stable
    /// handle reveal in sync with the panel's live resize.
    @Published var isCardHovered = false {
        didSet { if !isCardHovered { isMainAtRest = false } }
    }

    /// Live progress of the strips above the rows. The controller derives this from the
    /// panel's actual animated height so each point added above is consumed by a strip,
    /// leaving the shelf body and rows pixel-stationary.
    @Published var topStrip = TopStripProgress()

    /// True while the shelf is free-floating (torn off an edge or cursor-summoned).
    /// A free card remains movable regardless of the docked "Dragging Enabled" toggle,
    /// but its handle is still only revealed on hover.
    @Published var isFreeFloating = false

    /// True while a free-floating shelf is locked in place: the grab handle hides and
    /// whole-card drags are refused until it's unlocked or closed.
    @Published var isLockedInPlace = false

    /// The open shelf's name, drawn above the rows. Nil while there is only the one shelf.
    @Published var shelfTitle: ShelfTitle? {
        didSet { shelfTitleDidChange(from: oldValue) }
    }
    /// Counts arrivals on the main shelf from another one, which it answers by settling.
    @Published private(set) var homecomings = 0
    /// See `restOnMain()`.
    @Published private var isMainAtRest = false

    /// Main is just its rows. Other shelves always say where you are.
    var showsShelfTitle: Bool { shelfTitle?.isMain == false }

    /// What the round button under the card does, or nil while it is hidden.
    func shelfButton(isEmpty: Bool) -> ShelfTitle.Button? {
        guard isCardHovered, !isMainAtRest else { return nil }
        return shelfTitle?.button(isEmpty: isEmpty)
    }

    private func shelfTitleDidChange(from previous: ShelfTitle?) {
        if showsShelfTitle {
            isMainAtRest = false
            topStrip.title = 1
        } else if shelfTitle == nil {
            topStrip.title = 0
        }
        guard shelfTitle?.isMain == true, previous?.isMain == false else { return }
        restOnMain()
        homecomings += 1
    }

    /// The click that got here leaves the pointer on the card, which must not bring the
    /// button straight back.
    func restOnMain() {
        guard shelfTitle?.isMain == true else { return }
        isMainAtRest = isCardHovered
    }

    @Published var isRenamingShelf = false

    /// What the modifier currently held over the card would do, shown as motion.
    @Published var modifierHint: ModifierHint = .none

    var selectionAnchorItemID: UUID? { selectionPolicy.anchorItemID }

    func clickSelection(
        _ itemID: UUID,
        modifier: ShelfSelectionPolicy<UUID>.Modifier,
        orderedItemIDs: [UUID]
    ) {
        selectionPolicy.click(itemID, modifier: modifier, orderedItemIDs: orderedItemIDs)
        selectedItemIDs = selectionPolicy.selectedItemIDs
    }

    func contextClickSelection(_ itemID: UUID) {
        selectionPolicy.contextClick(itemID)
        selectedItemIDs = selectionPolicy.selectedItemIDs
    }

    func replaceSelection(_ itemIDs: Set<UUID>, anchorItemID: UUID? = nil) {
        selectionPolicy.replaceSelection(itemIDs, anchorItemID: anchorItemID)
        selectedItemIDs = selectionPolicy.selectedItemIDs
    }

    func removeFromSelection(_ itemIDs: Set<UUID>) {
        selectionPolicy.removeFromSelection(itemIDs)
        selectedItemIDs = selectionPolicy.selectedItemIDs
    }

    func clearSelection() {
        selectionPolicy.clearSelection()
        selectedItemIDs = selectionPolicy.selectedItemIDs
    }

    func addTransformPlaceholder(_ placeholder: TransformPlaceholder) {
        transformPlaceholders.append(placeholder)
    }

    func failTransformPlaceholder(_ id: UUID, message: String) {
        guard let index = transformPlaceholders.firstIndex(where: { $0.id == id }) else {
            return
        }
        transformPlaceholders[index].state = .failed(message)
    }

    func removeTransformPlaceholder(_ id: UUID) {
        transformPlaceholders.removeAll { $0.id == id }
    }

    func clearTransformPlaceholders() {
        transformPlaceholders.removeAll()
    }

    func dismissTransformFailures() {
        transformPlaceholders.removeAll {
            if case .failed = $0.state { return true }
            return false
        }
    }

    func showTransformResultDetail(_ detail: String, for itemID: UUID) {
        transformResultDetails[itemID] = detail
        transformResultClearTasks[itemID]?.cancel()
        transformResultClearTasks[itemID] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.transformResultDetails[itemID] = nil
            self?.transformResultClearTasks[itemID] = nil
        }
    }

    func clearTransformResultDetails() {
        for task in transformResultClearTasks.values { task.cancel() }
        transformResultClearTasks.removeAll()
        transformResultDetails.removeAll()
    }

    func displayEntries(for items: [StoredItem]) -> [ShelfDisplayEntry] {
        let itemIDs = Set(items.map(\.id))
        var entries: [ShelfDisplayEntry] = []
        for item in items {
            let placeholders = transformPlaceholders.filter { $0.sourceItemID == item.id }
            if let replacement = placeholders.first(where: \.isPendingReplacement) {
                entries.append(.transform(replacement))
                entries.append(contentsOf: placeholders
                    .filter { $0.id != replacement.id }
                    .map(ShelfDisplayEntry.transform))
            } else {
                entries.append(.item(item))
                entries.append(contentsOf: placeholders.map(ShelfDisplayEntry.transform))
            }
        }
        entries.append(contentsOf: transformPlaceholders
            .filter { !itemIDs.contains($0.sourceItemID) }
            .map(ShelfDisplayEntry.transform))
        return entries
    }
}

/// How far the strips above the rows are open, from 0 to 1.
struct TopStripProgress: Equatable {
    var grabber: CGFloat = 0
    var title: CGFloat = 0

    var height: CGFloat {
        RowMetrics.grabberZoneHeight * grabber + RowMetrics.shelfTitleHeight * title
    }

    func moved(toward target: TopStripProgress, by fraction: CGFloat) -> TopStripProgress {
        guard fraction < 1 else { return target }
        let fraction = max(0, fraction)
        return TopStripProgress(
            grabber: grabber + (target.grabber - grabber) * fraction,
            title: title + (target.title - title) * fraction
        )
    }
}

/// Delete-button layout constants shared between the SwiftUI rendering (`ItemRowView`)
/// and the AppKit hit-testing (`ShelfHostView`) so the drawn button and its clickable
/// rect line up. Row height/spacing/padding live on `ShelfTheme`.
enum RowMetrics {
    /// Horizontal breathing room inside a labeled item chip.
    static let labeledRowHorizontalPadding: CGFloat = 10
    /// Gap between the file preview and its label.
    static let labeledRowSpacing: CGFloat = 10
    /// Delete button diameter.
    static let deleteDiameter: CGFloat = 20
    /// Trailing inset of the delete button from the row's right edge.
    static let deleteTrailingInset: CGFloat = 7
    /// Gap between the two trailing buttons when a row also offers a learned route.
    static let trailingActionSpacing: CGFloat = 4

    /// Room a title gives up so a second button doesn't cover its end.
    static let twoActionTitleInset = deleteDiameter * 2 + trailingActionSpacing * 2
        + deleteTrailingInset - labeledRowHorizontalPadding

    /// Distance from the row's trailing edge to the center of trailing button
    /// `index` (0 is the outermost — the delete button). Shared by the SwiftUI
    /// rendering and the AppKit hit math.
    static func trailingActionCenterInset(index: Int) -> CGFloat {
        deleteTrailingInset
            + deleteDiameter / 2
            + CGFloat(index) * (deleteDiameter + trailingActionSpacing)
    }
    /// Total height of the grab-handle strip drawn above the rows when the shelf holds
    /// items. Part of the row-geometry contract: the SwiftUI layout, the AppKit hit
    /// math, and the controller's height estimate all include it.
    static let grabberZoneHeight: CGFloat = 16
    /// The shelf's name line, below the grab-handle strip. Part of the same row-geometry
    /// contract.
    static let shelfTitleHeight: CGFloat = 20
    static let shelfTitleMargin: CGFloat = 12
    static let shelfTitleFont = NSFont.systemFont(ofSize: 11, weight: .semibold)

    static func shelfTitleWidth(_ name: String) -> CGFloat {
        ceil((name as NSString).size(withAttributes: [.font: shelfTitleFont]).width) + 1
    }

    /// Where the name sits on a card, `top` being the bottom of the grab-handle strip.
    static func shelfTitleFrame(name: String, cardWidth: CGFloat, top: CGFloat) -> NSRect {
        NSRect(
            x: shelfTitleMargin,
            y: top + 4,
            width: max(0, min(shelfTitleWidth(name), cardWidth - shelfTitleMargin * 2)),
            height: shelfTitleHeight - 4
        )
    }

    /// Room for the name on a card whose rows need less. Long names truncate instead.
    static func minimumCardWidth(shelfTitle title: ShelfTitle?) -> CGFloat {
        guard let title, !title.isMain else { return 0 }
        return min(200, shelfTitleWidth(title.name) + shelfTitleMargin * 2)
    }
    /// Size of the grabber capsule itself, centered in the zone.
    static let grabberWidth: CGFloat = 36
    static let grabberHeight: CGFloat = 5
    /// Height of the empty shelf's drop tile. Shared by SwiftUI layout and AppKit's
    /// window-size estimate.
    static let emptyTileHeight: CGFloat = 64
    /// A labeled item is a compact chip instead of a bar spanning the row lane. The
    /// width follows its visible title, remains capped by the available lane, and only
    /// grows enough to hold the trailing action while that action is visible.
    static func itemRowWidth(
        title: String,
        theme: ShelfTheme,
        showsLabels: Bool,
        showsAction: Bool,
        showsRouteAction: Bool = false,
        maximumWidth: CGFloat
    ) -> CGFloat {
        let boundedMaximum = max(0, maximumWidth)
        guard showsLabels else { return boundedMaximum }

        let fontWeight: NSFont.Weight = theme.style == .glass ? .medium : .regular
        let font = NSFont.systemFont(ofSize: theme.titleSize, weight: fontWeight)
        let titleWidth = ceil(
            (title as NSString).size(withAttributes: [.font: font]).width
        )
        // The route button is only drawn on hover, but its room is reserved the whole
        // time: a card that widened under the pointer would shift every other row. A
        // theme with no trailing actions at all keeps none of this space.
        var actionWidth: CGFloat = 0
        if showsAction {
            actionWidth = deleteDiameter + deleteTrailingInset
            if showsRouteAction {
                actionWidth += deleteDiameter + trailingActionSpacing
            }
        }
        let desiredWidth =
            labeledRowHorizontalPadding * 2
            + theme.iconSize
            + labeledRowSpacing
            + titleWidth
            + actionWidth
        return min(boundedMaximum, desiredWidth)
    }

    /// Width of a populated card whose rows hug their titles. The user's Width setting
    /// supplies `maximumWidth`; it is a truncation ceiling, not forced empty space.
    static func contentHuggingCardWidth(
        rows: [(title: String, showsAction: Bool, showsRouteAction: Bool)],
        theme: ShelfTheme,
        maximumWidth: CGFloat
    ) -> CGFloat {
        let boundedMaximum = max(0, maximumWidth)
        let maximumRowWidth = max(
            0,
            boundedMaximum - theme.contentPadding * 2
        )
        let widestRow = rows.map {
            itemRowWidth(
                title: $0.title,
                theme: theme,
                showsLabels: true,
                showsAction: $0.showsAction,
                showsRouteAction: $0.showsRouteAction,
                maximumWidth: maximumRowWidth
            )
        }.max() ?? 0
        return min(
            boundedMaximum,
            widestRow + theme.contentPadding * 2
        )
    }

    /// Keep rows at the width they have at the standard (100%) card size when the
    /// card itself is widened. The extra width belongs to the card as breathing room,
    /// rather than stretching every entry into a long bar. Cards narrower than the
    /// standard size still give rows all available room so content never clips.
    static func rowLaneWidth(availableWidth: CGFloat, widthScale: CGFloat) -> CGFloat {
        availableWidth / max(widthScale, 1)
    }

    /// Horizontal inset that centers the standard-width row lane in a widened card.
    /// Shared by SwiftUI layout and AppKit row/delete/arrival hit-testing.
    static func rowLaneInset(availableWidth: CGFloat, widthScale: CGFloat) -> CGFloat {
        max(0, (availableWidth - rowLaneWidth(
            availableWidth: availableWidth,
            widthScale: widthScale
        )) / 2)
    }

    /// Square preview size in deck mode. It fills the standard-width row lane while
    /// staying inside the card's existing body height, leaving the outer shelf frame
    /// untouched.
    static func stackedPreviewSide(
        availableWidth: CGFloat,
        widthScale: CGFloat,
        availableHeight: CGFloat,
        contentPadding: CGFloat
    ) -> CGFloat {
        min(
            rowLaneWidth(availableWidth: availableWidth, widthScale: widthScale),
            max(0, availableHeight - contentPadding * 2)
        )
    }

    /// Vertical distance between the leading edges of cards in deck mode. A fraction
    /// of each card remains exposed even when there is ample room, preserving the deck
    /// appearance; when space is tight, cards overlap further instead of growing the
    /// window.
    static func stackedRowPitch(
        availableHeight: CGFloat,
        rowCount: Int,
        rowHeight: CGFloat,
        rowSpacing: CGFloat,
        contentPadding: CGFloat
    ) -> CGFloat {
        guard rowCount > 1 else { return 0 }
        let usableHeight = max(rowHeight, availableHeight - contentPadding * 2)
        let deckPitch = min(rowHeight + rowSpacing, max(8, rowHeight * 0.32))
        return min(
            deckPitch,
            max(0, (usableHeight - rowHeight) / CGFloat(rowCount - 1))
        )
    }

    static func stackedContentHeight(
        rowCount: Int,
        rowHeight: CGFloat,
        pitch: CGFloat,
        contentPadding: CGFloat
    ) -> CGFloat {
        guard rowCount > 0 else { return 0 }
        return contentPadding * 2 + rowHeight + CGFloat(rowCount - 1) * pitch
    }
}
