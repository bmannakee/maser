// The review agent's `blueprint` diagrams: checked, laid out, and marked for maser's native canvas.
//
// A `blueprint` diagram's source is a Blueprint `BatchMutation` in JSON: nodes, edges and an optional layout. maser
// reads only those, refuses source it can't draw safely (too big, edges to missing nodes, coordinates out of range), and
// builds the `CanvasDocument` the canvas draws with Metal, so no web view or script is involved (RC-28). The node and
// edge IDs are exact, so the grounding check (RC-29) knows which of the agent's elements are drawn, and a citation on an
// element and a `codeRef` on its node are kept the same.

import BlueprintCore
import Foundation

/// Builds and marks `blueprint` diagrams.
public enum BlueprintDiagram {
    /// The most nodes a diagram may have.
    public static let maxNodes = 200
    /// The most edges a diagram may have.
    public static let maxEdges = 400
    /// The furthest from the origin a node may be placed, in canvas points.
    static let maxCoordinate = 100_000.0
    /// The largest a node may be, in canvas points.
    static let maxSize = 5_000.0

    /// A diagram built for the canvas.
    public struct Drawing: Sendable {
        /// The diagram, with an element added for each node that cites code through its `codeRef` and isn't listed.
        public let diagram: Diagram
        /// The document the canvas draws, laid out.
        public let document: CanvasDocument
        /// The IDs of its nodes and edges.
        public let ids: Set<String>
    }

    /// Why a `blueprint` diagram's source mustn't be drawn, if it mustn't.
    ///
    /// - Parameter source: The source, a `BatchMutation` in JSON.
    /// - Returns: A sentence for the agent and the user, or nil if it may be drawn.
    static func problem(in source: String) -> String? {
        let mutation: BatchMutation
        do {
            mutation = try JSONDecoder().decode(BatchMutation.self, from: Data(source.utf8))
        } catch {
            return "The blueprint source isn't a BatchMutation in JSON: \(Self.describe(error))"
        }
        return problem(in: mutation)
    }

    /// Why a mutation mustn't be drawn, if it mustn't.
    ///
    /// - Parameter mutation: The decoded source.
    /// - Returns: A sentence, or nil.
    private static func problem(in mutation: BatchMutation) -> String? {
        let nodes = mutation.upsertNodes ?? []
        let edges = mutation.upsertEdges ?? []
        guard !nodes.isEmpty else { return "The diagram has no nodes: give them in upsertNodes." }
        guard nodes.count <= maxNodes, edges.count <= maxEdges else {
            return "The diagram is too big (\(nodes.count) nodes, \(edges.count) edges; the most is \(maxNodes) and \(maxEdges))."
        }
        let nodeIDs = nodes.map(\.id)
        let allIDs = nodeIDs + edges.map(\.id)
        if let empty = allIDs.first(where: { $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            return "Every node and edge needs an id (found \"\(empty)\")."
        }
        var seen = Set<String>()
        for id in allIDs where !seen.insert(id).inserted {
            return "The id \"\(id)\" is used twice; node and edge ids must all differ."
        }
        let known = Set(nodeIDs)
        for edge in edges {
            guard let from = edge.fromNode, let to = edge.toNode else {
                return "Edge \(edge.id) needs fromNode and toNode."
            }
            for end in [from, to] where !known.contains(end) {
                return "Edge \(edge.id) goes to \(end), which isn't a node."
            }
            if let width = edge.strokeWidth, !(0.25...12).contains(width) {
                return "Edge \(edge.id) has strokeWidth \(width); use 0.25 to 12."
            }
        }
        let parents = Dictionary(
            nodes.compactMap { node in node.parentId.map { (node.id, $0) } }, uniquingKeysWith: { a, _ in a })
        for (child, parent) in parents {
            guard known.contains(parent) else { return "Node \(child)'s parentId \(parent) isn't a node." }
            var visited: Set = [child]
            var current = parent
            while let next = parents[current] {
                guard visited.insert(current).inserted else { return "Node \(child)'s parents form a loop." }
                current = next
            }
        }
        for node in nodes {
            for (name, value) in [("x", node.x), ("y", node.y)] {
                if let value, !(-maxCoordinate...maxCoordinate).contains(value) {
                    return "Node \(node.id) has \(name) \(value); keep positions within ±\(Int(maxCoordinate))."
                }
            }
            for (name, value) in [("width", node.width), ("height", node.height)] {
                if let value, !(1...maxSize).contains(value) {
                    return "Node \(node.id) has \(name) \(value); use 1 to \(Int(maxSize))."
                }
            }
        }
        if let layout = mutation.layout {
            for (name, value) in [
                ("nodeSpacing", layout.nodeSpacing), ("rankSpacing", layout.rankSpacing),
                ("groupPadding", layout.groupPadding), ("snapToGrid", layout.snapToGrid),
            ] where !(0...1_000).contains(value) {
                return "The layout's \(name) is \(value); use 0 to 1000."
            }
        }
        return nil
    }

    /// Builds the canvas document for a `blueprint` diagram.
    ///
    /// Only the source's `title`, `upsertNodes`, `upsertEdges` and `layout` are read; anything else, such as
    /// `repoRoot` or deletions, is ignored. Without a layout, a diagram whose nodes don't all have `x` and `y` is laid
    /// out top to bottom by rank. A node's `codeRef` becomes its element's citation when the element gives none, or a
    /// new element when there is none, so the grounding check covers it; then each node's `codeRef` is set to its
    /// element's citation, so the canvas shows only what was checked.
    ///
    /// - Parameter diagram: The diagram; its format must be `blueprint`.
    /// - Returns: The drawing.
    /// - Throws: `DiagramRenderer.Failure` with `Diagram.sourceProblem`.
    public static func draw(_ diagram: Diagram) throws -> Drawing {
        if let problem = diagram.sourceProblem { throw DiagramRenderer.Failure(errorDescription: problem) }
        guard diagram.format == .blueprint,
            let source = try? JSONDecoder().decode(BatchMutation.self, from: Data(diagram.source.utf8))
        else { throw DiagramRenderer.Failure(errorDescription: "That isn't a blueprint diagram.") }

        var elements = diagram.elements
        var nodes = source.upsertNodes ?? []
        for index in nodes.indices {
            let node = nodes[index]
            let written = node.codeRef.map { codeRef in
                codeRef.path + (codeRef.line.map { start in ":\(start)\(codeRef.endLine.map { "-\($0)" } ?? "")" } ?? "")
            }
            if let listed = elements.firstIndex(where: { $0.id == node.id }) {
                if elements[listed].citation == nil, let written {
                    elements[listed] = Diagram.Element(id: node.id, citation: written, change: elements[listed].change)
                }
            } else if let written {
                elements.append(Diagram.Element(id: node.id, citation: written))
            }
            // The node shows its element's citation, or none if it doesn't parse, so what the canvas shows is what the
            // grounding check read.
            let citation = elements.first { $0.id == node.id }?.citation
            nodes[index].codeRef = citation.flatMap(Citation.init).map { citation in
                CodeReference(path: citation.path, line: citation.lines.lowerBound, endLine: citation.lines.upperBound)
            }
        }
        let placed = nodes.allSatisfy { $0.x != nil && $0.y != nil }
        let mutation = BatchMutation(
            title: diagram.title, replaceAll: true, upsertNodes: nodes, upsertEdges: source.upsertEdges,
            layout: source.layout ?? (placed ? nil : LayoutOptions(algorithm: .hierarchical, direction: .topToBottom)))
        let engine = GraphEngine()
        engine.apply(mutation, recordUndo: false)
        let document = engine.document
        return Drawing(
            diagram: Diagram(title: diagram.title, format: diagram.format, source: diagram.source, elements: elements),
            document: document, ids: Set(document.nodes.map(\.id) + document.edges.map(\.id)))
    }

    /// The canvas's marks for a diagram: a colored outline and badge for each change, and a warning for each flagged
    /// element, which wins the badge.
    ///
    /// - Parameters:
    ///   - drawn: The drawn diagram.
    ///   - document: Its canvas document.
    /// - Returns: The marks for nodes and for edges, by ID.
    public static func annotations(for drawn: AgentDiagram, in document: CanvasDocument) -> (
        nodes: [String: ElementAnnotation], edges: [String: ElementAnnotation]
    ) {
        let flagged = Set(drawn.flagged.map(\.id))
        let nodeIDs = Set(document.nodes.map(\.id))
        let edgeIDs = Set(document.edges.map(\.id))
        var marks: [String: ElementAnnotation] = [:]
        for element in drawn.diagram.elements where marks[element.id] == nil {
            var mark = ElementAnnotation()
            switch element.change {
            case .added?: mark = ElementAnnotation(outlineColor: MarkColor.added, badgeText: "+added")
            case .changed?: mark = ElementAnnotation(outlineColor: MarkColor.changed, badgeText: "~changed")
            case .removed?:
                mark = ElementAnnotation(outlineColor: MarkColor.removed, badgeText: "-removed", dashed: true, opacity: 0.78)
            case .unchanged?, nil: break
            }
            if flagged.contains(element.id) {
                mark.warningColor = MarkColor.flagged
                mark.badgeText = "flagged"
                mark.badgeColor = MarkColor.flagged
            }
            if mark != ElementAnnotation() { marks[element.id] = mark }
        }
        return (marks.filter { nodeIDs.contains($0.key) }, marks.filter { edgeIDs.contains($0.key) })
    }

    /// The marks' colors: the change colors of Mermaid diagrams, and a deeper red for flags.
    enum MarkColor {
        static let added = RGBAColor(hex: "#2da44e")
        static let changed = RGBAColor(hex: "#d4a72c")
        static let removed = RGBAColor(hex: "#cf222e")
        static let flagged = RGBAColor(hex: "#a40e26")
    }

    /// A short description of a decoding error: what was wrong, and where.
    ///
    /// - Parameter error: The error.
    /// - Returns: A sentence fragment.
    private static func describe(_ error: Error) -> String {
        guard let error = error as? DecodingError else { return error.localizedDescription }
        let (context, what): (DecodingError.Context, String) =
            switch error {
            case .typeMismatch(_, let context): (context, "wrong type")
            case .valueNotFound(_, let context): (context, "missing value")
            case .keyNotFound(let key, let context): (context, "missing \(key.stringValue)")
            case .dataCorrupted(let context): (context, "not valid JSON")
            @unknown default: (DecodingError.Context(codingPath: [], debugDescription: ""), "unreadable")
            }
        let path = context.codingPath.map { $0.intValue.map { "[\($0)]" } ?? ".\($0.stringValue)" }.joined()
        return path.isEmpty ? "\(what)." : "\(what) at \(path)."
    }
}
