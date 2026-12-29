import UIKit

// MARK: - Stage Manager Continuous Breakpoints & Live Area Quick Filter (#1503)

enum StageManagerBrowseLayout {
    /// Smoothly adapts landscape/live grid column counts across compact iPhone,
    /// iPad Stage Manager narrow windows, split-screen, and external wide displays.
    static func landscapeColumns(for width: CGFloat) -> Int {
        switch width {
        case ..<540: return 2
        case 540..<820: return 3
        case 820..<1140: return 4
        case 1140..<1480: return 5
        default: return 6
        }
    }

    static func posterColumns(for width: CGFloat) -> Int {
        switch width {
        case ..<460: return 2
        case 460..<680: return 3
        case 680..<960: return 4
        case 960..<1280: return 5
        default: return 6
        }
    }
}

enum LiveAreaQuickFilter {
    static let allAreaLabel = "全部分区"

    /// Extracts deduplicated live broadcast areas/categories ordered by frequency (#1503).
    static func availableAreas(from cards: [MediaCard]) -> [String] {
        var counts: [String: Int] = [:]
        var firstSeen: [String: Int] = [:]
        for (idx, card) in cards.enumerated() {
            let area = card.categoryTag.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !area.isEmpty else { continue }
            counts[area, default: 0] += 1
            if firstSeen[area] == nil { firstSeen[area] = idx }
        }
        guard counts.count > 1 else { return [] }
        let sorted = counts.keys.sorted { lhs, rhs in
            let c1 = counts[lhs] ?? 0
            let c2 = counts[rhs] ?? 0
            if c1 != c2 { return c1 > c2 }
            return (firstSeen[lhs] ?? 0) < (firstSeen[rhs] ?? 0)
        }
        return [allAreaLabel] + Array(sorted.prefix(12))
    }

    /// Filters live cards by selected area label (`nil` or `allAreaLabel` keeps all).
    static func filter(_ cards: [MediaCard], area: String?) -> [MediaCard] {
        guard let area, !area.isEmpty, area != allAreaLabel else { return cards }
        return cards.filter { $0.categoryTag.trimmingCharacters(in: .whitespacesAndNewlines) == area }
    }
}
