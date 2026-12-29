import AppKit
import SwiftUI

/// Where a swipe is heading, said beside the card while it gives way.
struct ShelfSwipeHint: Equatable {
    /// Empty for the main shelf, which has a house instead.
    var name: String
    var isEmpty: Bool
    var step: Int
    var isNew = false

    /// On the side the shelf comes from, or the other one where the card is against the edge
    /// of the screen. A card as wide as the screen has it below its pile, or above.
    static func frame(size: NSSize, card: NSRect, step: Int, screen: NSRect) -> NSRect {
        let gap: CGFloat = 10
        // The card moves away from the side the shelf comes from, toward the other.
        let right = card.maxX + gap + (step < 0 ? ShelfSwipeTracker.maximumPull : 0)
        let left = card.minX - gap - size.width - (step > 0 ? ShelfSwipeTracker.maximumPull : 0)
        let y = min(max(card.midY - size.height / 2, screen.minY), screen.maxY - size.height)
        for x in step > 0 ? [right, left] : [left, right]
        where x >= screen.minX && x + size.width <= screen.maxX {
            return NSRect(origin: NSPoint(x: x, y: y), size: size)
        }
        let below = card.minY - ShelfPileLayout.fullEdgesHeight - gap - size.height
        return NSRect(
            x: min(max(card.midX - size.width / 2, screen.minX), screen.maxX - size.width),
            y: below >= screen.minY ? below : card.maxY + gap,
            width: size.width, height: size.height
        )
    }
}

extension [ShelfPileEntry] {
    func hint(swiping step: Int, startsNew: Bool) -> ShelfSwipeHint {
        guard case let .shelf(id) = stop(swiping: step, startsNew: startsNew) else {
            return ShelfSwipeHint(name: "New shelf", isEmpty: true, step: step, isNew: true)
        }
        let shelf = first { $0.shelfID == id }
        return ShelfSwipeHint(name: shelf?.name ?? "", isEmpty: shelf?.itemCount ?? 0 == 0, step: step)
    }
}

@MainActor
final class ShelfSwipeLabel {
    let panel = ShelfPanel(contentRect: .zero)
    private(set) var hint: ShelfSwipeHint?

    init() {
        panel.ignoresMouseEvents = true
        panel.alphaValue = 0
    }

    func show(_ hint: ShelfSwipeHint, pulled distance: CGFloat, card: NSRect, over window: NSWindow, theme: ShelfTheme) {
        guard let screen = window.screen?.visibleFrame else { return }
        if hint != self.hint {
            self.hint = hint
            let view = NSHostingView(rootView: ShelfSwipeLabelView(hint: hint, theme: theme))
            panel.contentView = view
            // The shadow needs the margin; the frame is about the label itself.
            let margin = ShelfSwipeLabelView.margin
            let size = view.fittingSize
            let label = NSSize(width: size.width - margin * 2, height: size.height - margin * 2)
            panel.setFrame(
                ShelfSwipeHint.frame(size: label, card: card, step: hint.step, screen: screen)
                    .insetBy(dx: -margin, dy: -margin),
                display: true
            )
        }
        panel.alphaValue = min(1, abs(distance) / 12)
        if !panel.isVisible { panel.order(.above, relativeTo: window.windowNumber) }
    }

    func hide() {
        guard hint != nil else { return }
        hint = nil
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.hint == nil else { return }
                self.panel.orderOut(nil)
            }
        }
    }
}

struct ShelfSwipeLabelView: View {
    static let margin: CGFloat = 6

    let hint: ShelfSwipeHint
    let theme: ShelfTheme

    var body: some View {
        HStack(spacing: 6) {
            if hint.step < 0 { chevron("chevron.left") }
            if hint.isNew { Image(systemName: "plus") }
            if hint.name.isEmpty {
                Image(systemName: "house.fill")
                if hint.isEmpty { Text("Empty") }
            } else {
                Text(hint.name).lineLimit(1).frame(maxWidth: 160)
            }
            if hint.step > 0 { chevron("chevron.right") }
        }
        .font(.system(size: 12, weight: .semibold))
        .fixedSize()
        .padding(.horizontal, 11)
        .frame(height: 28)
        .background(Capsule().fill(theme.pileFill))
        .overlay(Capsule().strokeBorder(theme.cardStrokeColor, lineWidth: theme.cardStrokeWidth))
        .shadow(color: .black.opacity(0.25), radius: 2.5, y: 1)
        .padding(Self.margin)
    }

    private func chevron(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.secondary)
    }
}
