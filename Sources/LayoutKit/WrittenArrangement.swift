import CoreGraphics

extension LayoutWork {
    /// Places vertices up and down the way the text reads (``LayeredLayout/Arrangement-swift.enum/written``).
    mutating func placeAsWritten(rowGap: CGFloat) {
        var arrangement = WrittenArrangement(of: self, rowGap: rowGap)
        for (vertex, y) in arrangement.rows() { vertices[vertex].y = y }
        var filled = [[Int]](repeating: [], count: (vertices.map(\.column).max() ?? 0) + 1)
        for vertex in vertices.indices { filled[vertices[vertex].column].append(vertex) }
        columns = filled.map { $0.sorted { (vertices[$0].y, vertices[$0].rank) < (vertices[$1].y, vertices[$1].rank) } }
        findSegmentsBetweenColumns()
    }
}

/// Arranges a graph's trees as they're written: each child to the right of its parent, the first level with it and the
/// rest below in order, and each tree below the ones before it. A branch keeps its shape and moves as one, up until it
/// meets what's above it in any of its columns.
private struct WrittenArrangement {
    /// Vertices placed relative to their first, and how far down and up they reach in each column.
    struct Branch {
        var places: [(vertex: Int, y: CGFloat)] = []
        var tops: [Int: CGFloat] = [:]
        var bottoms: [Int: CGFloat] = [:]

        mutating func add(_ branch: Branch, at y: CGFloat) {
            places += branch.places.map { ($0.vertex, $0.y + y) }
            for (column, top) in branch.tops { tops[column] = min(tops[column] ?? .infinity, top + y) }
            for (column, bottom) in branch.bottoms { bottoms[column] = max(bottoms[column] ?? -.infinity, bottom + y) }
        }

        /// How far down this must go to be `gap` below `other` in every column they share, or nil when they share none.
        func depth(below other: Branch, gap: CGFloat) -> CGFloat? {
            tops.compactMap { column, top in other.bottoms[column].map { $0 + gap - top } }.max()
        }
    }

    let work: LayoutWork
    let rowGap: CGFloat
    /// The edges out of each vertex: those to its children in their written order, then those that only go past them.
    private var outgoing: [[Int]]
    /// Which vertices are in a branch already, as one fed from several is only under the first.
    private var isPlaced: [Bool]

    init(of work: LayoutWork, rowGap: CGFloat) {
        self.work = work
        self.rowGap = rowGap
        isPlaced = [Bool](repeating: false, count: work.vertices.count)
        outgoing = [[Int]](repeating: [], count: work.vertices.count)
        for number in work.edges.indices where !work.chains[number].isEmpty { outgoing[work.edges[number].from].append(number) }
        outgoing = outgoing.map { edges in
            edges.sorted { a, b in
                let first = isInTree(a)
                guard first == isInTree(b) else { return first }
                return (work.edges[a].to, a) < (work.edges[b].to, b)
            }
        }
    }

    /// Whether an edge leads to a child: not one to a tree of its own, nor one turned round to break a cycle.
    private func isInTree(_ edge: Int) -> Bool {
        !work.graph.edges[edge].startsTree && !work.reversed.contains(edge)
    }

    /// Every vertex's middle, up and down.
    mutating func rows() -> [(vertex: Int, y: CGFloat)] {
        var children = Set<Int>()
        var tapped: [Int: [Int]] = [:]
        for edge in outgoing.joined() {
            if isInTree(edge) {
                children.insert(work.edges[edge].to)
            } else {
                tapped[work.edges[edge].to, default: []].append(work.edges[edge].from)
            }
        }
        var all = Branch()
        var level: CGFloat = 0
        var y: [Int: CGFloat] = [:]
        for root in work.graph.nodes.indices where !children.contains(root) {
            let tree = branch(from: root)
            // No higher than the tree before it, or than what it taps, so its line goes level or down.
            level = max(level, (tapped[root] ?? []).compactMap { y[$0] }.max() ?? level, tree.depth(below: all, gap: rowGap) ?? level)
            all.add(tree, at: level)
            for (vertex, place) in tree.places { y[vertex] = place + level }
        }
        return all.places
    }

    /// A vertex with everything under it that isn't placed yet.
    private mutating func branch(from vertex: Int) -> Branch {
        isPlaced[vertex] = true
        let half = work.vertices[vertex].size.height / 2
        let column = work.vertices[vertex].column
        var branch = Branch(places: [(vertex, 0)], tops: [column: -half], bottoms: [column: half])
        var level: CGFloat = 0
        for edge in outgoing[vertex] {
            var child = passage(of: edge)
            let target = work.edges[edge].to
            if isInTree(edge), !isPlaced[target] { child.add(self.branch(from: target), at: 0) }
            guard !child.places.isEmpty else { continue }
            level = max(level, child.depth(below: branch, gap: rowGap) ?? level)
            branch.add(child, at: level)
        }
        return branch
    }

    /// The way a long edge takes past the columns it crosses, level with where it's going.
    private func passage(of edge: Int) -> Branch {
        var passage = Branch()
        for bend in work.chains[edge].dropFirst().dropLast() {
            // An edge needs only half the room beside it that a node does.
            let half = (work.vertices[bend].size.height - rowGap) / 2
            passage.add(Branch(places: [(bend, 0)], tops: [work.vertices[bend].column: -half], bottoms: [work.vertices[bend].column: half]), at: 0)
        }
        return passage
    }
}
