import CoreGraphics

/// A tile's label: its lines from the top, those there are.
struct TileLabel {
    var title: StageText?
    var detail: StageText?
    /// What the module's doing now, or what's becoming of it.
    var note: StageText?

    var lines: [StageText] { [title, detail, note].compactMap { $0 } }
}

/// Fits tiles' labels in a tilted view, where rows of tiles are seen closer together than their labels are tall: a line that
/// would run into another tile or its label is left out rather than drawn over it. Names stay, then what a module's doing
/// now, then what it is; the hover card gives them all.
@MainActor
struct TiltedLabels {
    private let sight: Sight
    private let shaper: TextShaper
    private var taken = SeenAreas()

    init(among tiles: [StageTile], seenBy sight: Sight, shaper: TextShaper) {
        self.sight = sight
        self.shaper = shaper
        let view = CGRect(origin: .zero, size: sight.viewSize)
        for tile in tiles {
            guard let seen = sight.area(of: tile) else { continue }
            // Only what's in the view, since a tile close by can be seen as far larger than it.
            let shown = seen.intersection(view)
            if !shown.isEmpty { taken.insert(shown) }
        }
    }

    mutating func fit(_ labels: [TileLabel]) -> [StageText] {
        var fitted = labels.compactMap(\.title)
        for title in fitted { taken.insert(area(of: title)) }
        for label in labels {
            let detail = label.detail.flatMap(clear)
            guard let note = label.note else {
                if let detail { fitted.append(place(detail)) }
                continue
            }
            if let detail, let note = clear(note) {
                fitted += [place(detail), place(note)]
            } else if let raised = label.detail.map({ note.moved(toLineOf: $0) }).flatMap(clear) ?? clear(note) {
                fitted.append(place(raised))
            }
        }
        return fitted
    }

    private func clear(_ line: StageText) -> StageText? { taken.touch(area(of: line)) ? nil : line }

    private mutating func place(_ line: StageText) -> StageText {
        taken.insert(area(of: line))
        return line
    }

    private func area(of line: StageText) -> CGRect {
        let size = line.font.size
        return sight.area(ofLabel: CGRect(x: line.origin.x, y: line.origin.y - size * 0.8, width: shaper.width(of: line.string, font: line.font), height: size), of: line.anchor)
    }
}

/// Areas of the view, kept by how far down it they are so that finding whether something touches one doesn't mean asking all
/// of them.
struct SeenAreas {
    private var bands: [Int: [CGRect]] = [:]
    private static let band: CGFloat = 32

    mutating func insert(_ area: CGRect) {
        for band in Self.bands(of: area) { bands[band, default: []].append(area) }
    }

    func touch(_ area: CGRect) -> Bool {
        Self.bands(of: area).contains { bands[$0]?.contains { $0.intersects(area) } == true }
    }

    private static func bands(of area: CGRect) -> ClosedRange<Int> {
        Int((area.minY / band).rounded(.down))...Int((area.maxY / band).rounded(.down))
    }
}

extension StageText {
    func moved(toLineOf other: StageText) -> StageText {
        var moved = self
        moved.origin.y = other.origin.y
        return moved
    }
}
