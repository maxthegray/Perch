import SwiftUI

/// What the pile draws. `ShelfPileController` owns the clicks and the window.
@MainActor
final class ShelfPileModel: ObservableObject {
    struct Geometry {
        var window = NSRect.zero
        var tucked: [NSRect] = []
        var spread: [NSRect] = []
        var card = NSRect.zero
        var cardCornerRadius: CGFloat = 0
        var list = NSRect.zero
        /// How much of the list is scrolled out of sight at each end.
        var hiddenAbove: CGFloat = 0
        var hiddenBelow: CGFloat = 0

        /// From the screen into the window, measured down from its top-left corner.
        func local(_ rect: NSRect) -> CGRect {
            CGRect(x: rect.minX - window.minX, y: window.maxY - rect.maxY, width: rect.width, height: rect.height)
        }
    }

    /// Everything but the open shelf.
    @Published var shelves: [ShelfPileEntry] = []
    @Published var geometry = Geometry()
    @Published var isSpread = false
    @Published var showsEdges = false
    @Published var hoveredID: String?
    enum Action { case rename, delete }
    @Published var hoveredAction: Action?
    @Published var renamingID: String?
    /// Previews are made only once someone looks.
    @Published var showsPreviews = false
}

struct ShelfPileView: View {
    @ObservedObject var model: ShelfPileModel
    @ObservedObject var themeStore: ThemeStore
    @ObservedObject var thumbnails: ThumbnailStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let nameFont = NSFont.systemFont(ofSize: 12.5, weight: .semibold)

    var body: some View {
        let geometry = model.geometry
        // An overlay, because a shelf taller than the window would push the rest of a
        // stack out of place.
        Color.clear.overlay(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                ForEach(Array(model.shelves.enumerated()), id: \.element.id) { index, shelf in
                    if geometry.tucked.indices.contains(index) {
                        slab(shelf, index: index)
                            .modifier(PilePlacement(
                                progress: model.isSpread ? 1 : 0,
                                reveal: model.showsEdges ? 1 : 0,
                                card: geometry.local(geometry.card),
                                tucked: geometry.local(geometry.tucked[index]),
                                spread: geometry.local(geometry.spread[index]),
                                index: index
                            ))
                            .animation(spreading, value: index)
                            .animation(spreading, value: model.isSpread)
                            .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.8), value: model.showsEdges)
                            .zIndex(-Double(index))
                            .transition(.opacity.animation(reduceMotion ? nil : .easeOut(duration: 0.2)))
                    }
                }
            }
        }
        // The card is translucent, so what lies behind it is left out.
        .mask {
            Rectangle()
                .overlay(alignment: .topLeading) {
                    let card = geometry.local(geometry.card)
                    RoundedRectangle(cornerRadius: geometry.cardCornerRadius, style: .continuous)
                        .frame(width: card.width, height: card.height)
                        .offset(x: card.minX, y: card.minY)
                        .blendMode(.destinationOut)
                }
                .overlay(alignment: .topLeading) { listEnds(geometry) }
                .compositingGroup()
        }
    }

    /// Erases a list that goes on past its ends, softly.
    private func listEnds(_ geometry: ShelfPileModel.Geometry) -> some View {
        let list = geometry.local(geometry.list)
        let fade: CGFloat = 20
        return ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                Color.black.frame(height: max(0, list.minY))
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: fade)
            }
            .opacity(model.isSpread ? min(1, geometry.hiddenAbove / fade) : 0)
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: fade)
                Color.black
            }
            .padding(.top, max(0, list.maxY - fade))
            .opacity(model.isSpread ? min(1, geometry.hiddenBelow / fade) : 0)
        }
        .blendMode(.destinationOut)
        .animation(.easeOut(duration: 0.2), value: model.isSpread)
    }

    private var spreading: Animation? {
        reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.8)
    }

    private func slab(_ shelf: ShelfPileEntry, index: Int) -> some View {
        let theme = themeStore.theme
        let shade = min(0.07 * Double(index), 0.3)
        let isHovered = model.hoveredID == shelf.id || (!model.isSpread && model.hoveredID != nil)
        let shape = RoundedRectangle(
            cornerRadius: model.isSpread ? theme.cardCornerRadius * 0.8 : theme.cardCornerRadius,
            style: .continuous
        )
        return shape
            .fill(theme.pileFill)
            .overlay(shape.fill(Color.primary.opacity(isHovered ? 0.09 : 0)))
            .overlay(shape.fill(Color.black.opacity(model.isSpread ? 0 : shade)))
            .overlay(shape.strokeBorder(theme.cardStrokeColor, lineWidth: theme.cardStrokeWidth))
            .overlay(alignment: .bottom) {
                contents(shelf)
                    .frame(height: ShelfPileLayout.shelfHeight)
                    .opacity(model.isSpread ? 1 : 0)
            }
            .animation(spreading, value: model.isSpread)
            .animation(.easeOut(duration: 0.14), value: model.hoveredID)
    }

    private func contents(_ shelf: ShelfPileEntry) -> some View {
        HStack(spacing: ShelfPileLayout.spacing) {
            if shelf.shelfID == nil {
                Image(systemName: "house.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Default Shelf")
            }
            if !shelf.previews.isEmpty {
                previews(shelf.previews)
            }
            if !shelf.name.isEmpty {
                Text(shelf.name)
                    .font(Font(Self.nameFont))
                    .lineLimit(1)
                    .opacity(model.renamingID == shelf.id ? 0 : 1)
            }
            Spacer(minLength: 0)
            if shelf.shelfID != nil, model.hoveredID == shelf.id || model.renamingID == shelf.id {
                HStack(spacing: 0) {
                    action("pencil", "Rename", isHovered: model.hoveredAction == .rename, color: .primary)
                    action("trash", "Delete", isHovered: model.hoveredAction == .delete, color: .red)
                }
            } else if shelf.itemCount > 0 {
                Text("\(shelf.itemCount)")
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 12)
            }
        }
        .padding(.leading, ShelfPileLayout.padding)
    }

    /// Drawn where `ShelfPileLayout` says it is clicked.
    private func action(_ symbol: String, _ label: String, isHovered: Bool, color: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(isHovered ? color : Color.primary.opacity(0.6))
            .frame(width: ShelfPileLayout.actionWidth)
            .accessibilityLabel(label)
    }

    private func previews(_ items: [StoredItem]) -> some View {
        HStack(spacing: ShelfPileLayout.previewStep - ShelfPileLayout.previewSize) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                Image(nsImage: (model.showsPreviews ? thumbnails.thumbnail(for: item) : nil) ?? item.iconImage())
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .frame(width: ShelfPileLayout.previewSize, height: ShelfPileLayout.previewSize)
                    .shadow(color: .black.opacity(0.35), radius: 1.5, y: 0.5)
                    .zIndex(Double(index))
            }
        }
    }
}

/// Moves a shelf from behind the card to its place under it, and on to its place in the
/// list. Only that movement is animated: every place follows the card as it resizes, without
/// lagging behind.
private struct PilePlacement: ViewModifier, Animatable {
    var progress: CGFloat
    var reveal: CGFloat
    let card: CGRect
    let tucked: CGRect
    let spread: CGRect
    let index: Int
    /// Its place in the list, on the way to `index` while a gap above it closes.
    private var row: CGFloat

    init(progress: CGFloat, reveal: CGFloat, card: CGRect, tucked: CGRect, spread: CGRect, index: Int) {
        (self.progress, self.reveal) = (progress, reveal)
        (self.card, self.tucked, self.spread) = (card, tucked, spread)
        self.index = index
        row = CGFloat(index)
    }

    nonisolated var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, CGFloat> {
        get { MainActor.assumeIsolated { AnimatablePair(AnimatablePair(progress, reveal), row) } }
        set {
            MainActor.assumeIsolated {
                (progress, reveal, row) = (newValue.first.first, newValue.first.second, newValue.second)
            }
        }
    }

    func body(content: Content) -> some View {
        func between(_ from: CGFloat, _ to: CGFloat) -> CGFloat { from + (to - from) * progress }
        let listed = spread.minY + (row - CGFloat(index)) * ShelfPileLayout.rowStep
        let hiding = (tucked.maxY - card.maxY + 2) * (1 - reveal)
        return content
            .frame(
                width: max(0, between(tucked.width, spread.width)),
                height: max(0, between(tucked.height, spread.height))
            )
            .offset(x: between(tucked.minX, spread.minX), y: between(tucked.minY - hiding, listed))
            .opacity(min(1, max(0, reveal * 2, progress)))
            .transaction { $0.animation = nil }
    }
}

/// The + or the house under the card.
struct ShelfRoundButton: View {
    @MainActor
    final class Model: ObservableObject {
        @Published var action: ShelfTitle.Button = .newShelf
        @Published var isShown = false
        @Published var isHovered = false
        @Published var isPressed = false
    }

    static let diameter: CGFloat = 28

    @ObservedObject var model: Model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: model.action == .main ? "house.fill" : "plus")
            .font(.system(size: model.action == .main ? 12 : 13, weight: .semibold))
            .foregroundStyle(Color(white: 0.17))
            .frame(width: Self.diameter, height: Self.diameter)
            .background(Circle().fill(Color(white: model.isHovered ? 1 : 0.95)))
            .shadow(color: .black.opacity(0.3), radius: 2.5, y: 1)
            .scaleEffect(model.isPressed ? 0.9 : (model.isShown || reduceMotion ? 1 : 0.6))
            .opacity(model.isShown ? 1 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.spring(response: 0.3, dampingFraction: 0.62), value: model.isShown)
            .animation(.easeOut(duration: 0.1), value: model.isPressed)
            .animation(.easeOut(duration: 0.12), value: model.isHovered)
    }
}
