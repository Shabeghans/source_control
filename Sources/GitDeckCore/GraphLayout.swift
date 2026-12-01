import Foundation

/// One line piece in a graph row. `top` pieces run from the row's top edge at `from` to the node row's
/// middle at `to`; bottom pieces run from the middle at `from` to the bottom edge at `to`.
public struct GraphSegment: Sendable, Hashable {
    public let from: Int
    public let to: Int
    public let color: Int
    public let top: Bool
}

public struct GraphRow: Sendable, Hashable {
    public let column: Int
    public let color: Int
    public let segments: [GraphSegment]
    public let width: Int
    public let isMerge: Bool
}

/// Assigns commits (in topological order) to lanes. Incremental, so pages can be appended.
public struct GraphLayout: Sendable {
    private struct Lane: Sendable { var hash: String; var color: Int }
    private var lanes: [Lane?] = []
    private var nextColor = 0

    public init() {}

    public mutating func add(_ commits: [Commit]) -> [GraphRow] {
        commits.map { add($0) }
    }

    public mutating func add(_ commit: Commit) -> GraphRow {
        let before = lanes
        var segments: [GraphSegment] = []

        let column: Int
        let color: Int
        if let idx = lanes.firstIndex(where: { $0?.hash == commit.hash }) {
            column = idx
            color = lanes[idx]!.color
        } else {
            column = freeSlot(excluding: nil)
            color = takeColor()
            if column == lanes.count { lanes.append(nil) }
        }

        // Top half: lanes that end here converge into the node; the rest pass straight through.
        for (i, lane) in before.enumerated() {
            guard let lane else { continue }
            if lane.hash == commit.hash {
                segments.append(GraphSegment(from: i, to: column, color: lane.color, top: true))
            } else {
                segments.append(GraphSegment(from: i, to: i, color: lane.color, top: true))
            }
        }
        for i in lanes.indices where lanes[i]?.hash == commit.hash { lanes[i] = nil }

        // Bottom half: route to the parents.
        var touched = Set<Int>()
        if let first = commit.parents.first {
            if let j = lanes.firstIndex(where: { $0?.hash == first }), j < column {
                segments.append(GraphSegment(from: column, to: j, color: lanes[j]!.color, top: false))
                touched.insert(j)
            } else {
                lanes[column] = Lane(hash: first, color: color)
                segments.append(GraphSegment(from: column, to: column, color: color, top: false))
                touched.insert(column)
            }
            for parent in commit.parents.dropFirst() {
                if let j = lanes.firstIndex(where: { $0?.hash == parent }) {
                    segments.append(GraphSegment(from: column, to: j, color: lanes[j]!.color, top: false))
                    touched.insert(j)
                } else {
                    let k = freeSlot(excluding: column)
                    if k == lanes.count { lanes.append(nil) }
                    let c = takeColor()
                    lanes[k] = Lane(hash: parent, color: c)
                    segments.append(GraphSegment(from: column, to: k, color: c, top: false))
                    touched.insert(k)
                }
            }
        }
        // Two lanes waiting for the same commit: fold the right one into the left one here.
        var firstIndex: [String: Int] = [:]
        for i in lanes.indices {
            guard let lane = lanes[i] else { continue }
            if let keep = firstIndex[lane.hash] {
                if !touched.contains(i) {
                    segments.append(GraphSegment(from: i, to: keep, color: lane.color, top: false))
                }
                lanes[i] = nil
                touched.insert(i)
            } else {
                firstIndex[lane.hash] = i
            }
        }
        for (i, lane) in lanes.enumerated() where lane != nil && !touched.contains(i) {
            segments.append(GraphSegment(from: i, to: i, color: lane!.color, top: false))
        }
        while let last = lanes.last, last == nil { lanes.removeLast() }

        let width = max(before.count, lanes.count, column + 1)
        return GraphRow(column: column, color: color, segments: segments, width: width, isMerge: commit.parents.count > 1)
    }

    private func freeSlot(excluding: Int?) -> Int {
        for (i, lane) in lanes.enumerated() where lane == nil && i != excluding { return i }
        return lanes.count
    }

    private mutating func takeColor() -> Int {
        defer { nextColor += 1 }
        return nextColor
    }
}
