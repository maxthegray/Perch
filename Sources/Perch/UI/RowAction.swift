/// What the buttons on the row under the pointer do. A selection gets one of each kind it
/// needs, and each takes only the items it fits.
enum RowAction: CaseIterable {
    case putBack
    /// Deletes for good, so it is only for what has nowhere to go back to.
    case remove

    var symbol: String {
        switch self {
        case .putBack: return "arrow.uturn.backward"
        case .remove: return "xmark"
        }
    }

    /// From the row's trailing edge inward.
    static func actions(for items: [StoredItem]) -> [RowAction] {
        allCases.filter { !$0.items(in: items).isEmpty }
    }

    func items(in items: [StoredItem]) -> [StoredItem] {
        items.filter { ($0.metadata.originPaths?.isEmpty == false) == (self == .putBack) }
    }
}
