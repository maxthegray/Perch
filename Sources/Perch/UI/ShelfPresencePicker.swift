import SwiftUI

/// The three answers to how much Perch should show up. None is lit for a mix of switches
/// that isn't one of them.
struct ShelfPresencePicker: View {
    static let question = "How much do you want to see Perch?"

    @Binding var selection: ShelfPresence?
    let hotKey: KeyCombo?

    var body: some View {
        HStack(spacing: 10) {
            ForEach(ShelfPresence.allCases, id: \.self) { choice in
                ShelfPresenceOption(
                    symbol: choice.symbol,
                    title: choice.title,
                    detail: choice.detail(hotKey: hotKey),
                    isSelected: selection == choice,
                    select: { selection = choice }
                )
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .animation(.easeOut(duration: 0.15), value: selection)
    }
}

private extension ShelfPresence {
    var symbol: String {
        switch self {
        case .often: return "bird.fill"
        case .sometimes: return "bird"
        case .onlyWhenUsed: return "moon.zzz"
        }
    }

    var title: String {
        switch self {
        case .often: return "A lot"
        case .sometimes: return "A little"
        case .onlyWhenUsed: return "Only when I use it"
        }
    }

    func detail(hotKey: KeyCombo?) -> String {
        switch self {
        case .often: return "Just touch the edge"
        case .sometimes: return "Rest at the edge, or hold ⌃\u{a0}Control there"
        case .onlyWhenUsed:
            let atEdge = "Hold ⌃\u{a0}Control at the edge"
            return hotKey.map { "\(atEdge), or press \($0.displayString)" } ?? atEdge
        }
    }
}

private struct ShelfPresenceOption: View {
    let symbol: String
    let title: String
    let detail: String
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: symbol)
                        .font(.system(size: 13))
                        .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        .symbolEffect(.bounce, value: isSelected)
                        .frame(width: 16, height: 16)
                    Text(title)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .lineLimit(1)
                }
                Text(detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 9)
                    .fill(isSelected ? AnyShapeStyle(.tint.opacity(0.14)) : AnyShapeStyle(.quaternary.opacity(0.5)))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 1.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityHint(detail)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}
