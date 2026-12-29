import AppKit

/// A shelf as the pile shows it. The open one is on the card rather than in the pile.
struct ShelfPileEntry: Identifiable {
    /// Nil for the main shelf.
    let shelfID: UUID?
    /// Empty for the main shelf.
    var name: String
    var itemCount: Int
    /// The first few items.
    var previews: [StoredItem]
    var isOpen: Bool

    var id: String { shelfID?.uuidString ?? "main" }
}

/// Where a swipe can lead.
enum ShelfSwipeStop: Equatable {
    /// Nil for the main shelf.
    case shelf(UUID?)
    /// Puts away what is on the main shelf, like the + button.
    case newShelf
}

extension [ShelfPileEntry] {
    /// Swiping goes round through the saved shelves and the main one, which is there to
    /// swipe to even while it is empty and left out of the pile. While it isn't empty, a new
    /// shelf comes after the last one.
    private func loop(startsNew: Bool) -> [ShelfSwipeStop] {
        [.shelf(nil)] + compactMap(\.shelfID).map { .shelf($0) } + (startsNew ? [.newShelf] : [])
    }

    func canSwipe(startsNew: Bool) -> Bool { loop(startsNew: startsNew).count > 1 }

    func stop(swiping step: Int, startsNew: Bool) -> ShelfSwipeStop {
        let loop = loop(startsNew: startsNew)
        guard let open = first(where: \.isOpen), let index = loop.firstIndex(of: .shelf(open.shelfID)) else {
            return .shelf(nil)
        }
        return loop[(index + step + loop.count) % loop.count]
    }
}

/// Where the shelves under the card are drawn and clicked, in screen coordinates.
struct ShelfPileLayout {
    enum Side {
        case left, right, center
    }

    /// Any more and it no longer looks like a pile. The rest hide behind the last one.
    private static let edges: [CGFloat] = [8, 7, 6, 5, 4]
    static let fullEdgesHeight = edges.reduce(0, +)
    static let shelfHeight: CGFloat = 44
    static let gap: CGFloat = 6
    static let rowStep = shelfHeight + gap
    static let previewSize: CGFloat = 25
    static let previewStep: CGFloat = 14
    static let previewCount = 3
    static let padding: CGFloat = 10
    static let spacing: CGFloat = 9
    static let actionWidth: CGFloat = 32
    private static let minimumSpreadWidth: CGFloat = 230

    /// Under the card, only their bottom edges showing.
    let tucked: [NSRect]
    /// Listed below the card, or beside it where there is no room.
    let spread: [NSRect]
    let restingWindow: NSRect
    let spreadWindow: NSRect
    let maxScroll: CGFloat
    let offset: CGFloat

    init(count: Int, card: NSRect, cornerRadius: CGFloat, screen: NSRect, side: Side, scrolled: CGFloat = 0) {
        let edges = Self.edgesHeight(count)
        tucked = (0..<count).map { index in
            let depth = min(index + 1, Self.edges.count)
            return NSRect(
                x: card.minX, y: card.minY - Self.edgesHeight(depth),
                width: card.width, height: min(Self.shelfHeight, card.height)
            )
            .insetBy(dx: card.width * 0.0225 * CGFloat(depth), dy: 0)
        }
        guard count > 0 else {
            spread = []
            restingWindow = .zero
            spreadWindow = .zero
            maxScroll = 0
            offset = 0
            return
        }

        // Up behind the card's rounded corners, which would otherwise show a gap.
        restingWindow = NSRect(
            x: card.minX, y: card.minY - edges,
            width: card.width, height: edges + min(cornerRadius, card.height)
        )

        let list = CGFloat(count) * Self.rowStep - Self.gap
        let margin: CGFloat = 8, distance: CGFloat = 8
        // A card parked beside the Dock already sits lower than the usual floor.
        let floor = min(screen.minY + margin, card.minY)
        let x, width, top, bottom: CGFloat
        if card.minY - distance - list >= floor {
            top = card.minY - distance
            bottom = top - list
            width = min(max(card.width, Self.minimumSpreadWidth), screen.width - margin * 2)
            let wanted: CGFloat = switch side {
            case .left: card.minX
            case .right: card.maxX - width
            case .center: card.midX - width / 2
            }
            x = min(max(wanted, screen.minX + margin), screen.maxX - margin - width)
        } else {
            top = min(card.minY + list, max(screen.maxY - margin, card.minY + Self.shelfHeight))
            bottom = max(top - list, floor)
            let roomLeft = card.minX - distance - screen.minX - margin
            let roomRight = screen.maxX - margin - card.maxX - distance
            let goesRight = side == .left || (side == .center && roomRight >= roomLeft)
            width = min(Self.minimumSpreadWidth, max(0, goesRight ? roomRight : roomLeft))
            x = goesRight ? card.maxX + distance : card.minX - distance - width
        }
        maxScroll = max(0, list - (top - bottom))
        spreadWindow = NSRect(x: x, y: bottom, width: width, height: top - bottom)
        let offset = min(max(scrolled, 0), maxScroll)
        self.offset = offset
        spread = (0..<count).map { index in
            NSRect(
                x: x,
                y: top + offset - CGFloat(index) * Self.rowStep - Self.shelfHeight,
                width: width,
                height: Self.shelfHeight
            )
        }
    }

    /// How far down a card may go: `margin` from the screen's edge, or more to keep the
    /// edges under it on the screen.
    static func lowestCard(above bottom: CGFloat, margin: CGFloat, shelves: Int) -> CGFloat {
        bottom + max(margin, edgesHeight(shelves) + (shelves > 0 ? 4 : 0))
    }

    /// How far the edges of this many shelves reach below the card.
    static func edgesHeight(_ shelves: Int) -> CGFloat {
        edges.prefix(shelves).reduce(0, +)
    }

    static func trash(in shelf: NSRect) -> NSRect {
        NSRect(x: shelf.maxX - actionWidth, y: shelf.minY, width: actionWidth, height: shelf.height)
    }

    static func pencil(in shelf: NSRect) -> NSRect {
        trash(in: shelf).offsetBy(dx: -actionWidth, dy: 0)
    }

    static func nameInset(previews: Int) -> CGFloat {
        guard previews > 0 else { return padding }
        return padding + previewSize + CGFloat(previews - 1) * previewStep + spacing
    }
}
