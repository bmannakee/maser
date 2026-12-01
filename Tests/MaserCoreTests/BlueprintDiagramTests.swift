// Tests for the review agent's `blueprint` diagrams: checking their source, laying them out for the native canvas,
// grounding them by their exact IDs, and the canvas's marks.
//
// The door is the one in `DiagramTests`, drawn as a Blueprint `BatchMutation` the way the tool's description asks.

import BlueprintCore
import Foundation
import Testing

@testable import MaserCore

/// Tests for `BlueprintDiagram` and Blueprint diagrams on `AgentDiagram`.
@Suite struct BlueprintDiagramTests {
    /// The door's states and transitions, with no positions, so maser lays it out.
    static let door = #"""
        {"upsertNodes": [
          {"id": "closed", "title": "closed", "kind": "state"},
          {"id": "opening", "title": "opening", "kind": "state"},
          {"id": "closing", "title": "closing", "kind": "state"},
          {"id": "todo", "title": "TODO", "kind": "note", "codeRef": {"path": "Sources/Door.swift", "line": 16}}],
         "upsertEdges": [
          {"id": "open", "fromNode": "closed", "toNode": "opening", "label": "open"},
          {"id": "obstructed", "fromNode": "closing", "toNode": "opening", "label": "obstructed"}],
         "repoRoot": "/etc", "deleteNodeIds": ["closed"]}
        """#

    /// A Blueprint diagram with the given source.
    static func diagram(_ source: String, elements: [Diagram.Element] = []) -> Diagram {
        Diagram(title: "Door", format: .blueprint, source: source, elements: elements)
    }

    /// Nodes and edges as JSON, for building sources.
    static func source(nodes: [String], edges: [String] = [], extra: String = "") -> String {
        #"{"upsertNodes": [\#(nodes.joined(separator: ","))], "upsertEdges": [\#(edges.joined(separator: ","))]\#(extra)}"#
    }

    @Test("REQ-CNV-002: Refuses Blueprint source the canvas can't draw safely") func sourceProblems() {
        #expect(Self.diagram(Self.door).sourceProblem == nil)
        let node = #"{"id": "a"}"#
        let cases: [(String, String)] = [
            ("not json", "isn't a BatchMutation in JSON"),
            (#"{"upsertNodes": [{"title": "no id"}]}"#, "missing id at .upsertNodes[0]"),
            (#"{"upsertEdges": []}"#, "no nodes"),
            (Self.source(nodes: [node, node]), "\"a\" is used twice"),
            (Self.source(nodes: [node], edges: [#"{"id": "a", "fromNode": "a", "toNode": "a"}"#]), "\"a\" is used twice"),
            (Self.source(nodes: [#"{"id": " "}"#]), "needs an id"),
            (Self.source(nodes: [node], edges: [#"{"id": "e", "fromNode": "a", "toNode": "b"}"#]), "goes to b"),
            (Self.source(nodes: [node], edges: [#"{"id": "e", "fromNode": "a"}"#]), "needs fromNode and toNode"),
            (
                Self.source(nodes: [node], edges: [#"{"id": "e", "fromNode": "a", "toNode": "a", "strokeWidth": 500}"#]),
                "strokeWidth"
            ),
            (Self.source(nodes: [#"{"id": "a", "parentId": "z"}"#]), "parentId z isn't a node"),
            (Self.source(nodes: [#"{"id": "a", "parentId": "b"}"#, #"{"id": "b", "parentId": "a"}"#]), "form a loop"),
            (Self.source(nodes: [#"{"id": "a", "x": 1e300}"#]), "keep positions within"),
            (Self.source(nodes: [#"{"id": "a", "width": 0}"#]), "width 0.0"),
            (Self.source(nodes: [node], extra: #", "layout": {"rankSpacing": 1e9}"#), "rankSpacing"),
            (
                Self.source(nodes: (0...BlueprintDiagram.maxNodes).map { #"{"id": "n\#($0)"}"# }),
                "too big (201 nodes"
            ),
        ]
        for (source, expected) in cases {
            let problem = Self.diagram(source).sourceProblem
            #expect(problem?.contains(expected) == true, "\(source.prefix(80)): \(problem ?? "nil")")
        }
        // Words Mermaid refuses are only text on the native canvas.
        #expect(Self.diagram(Self.source(nodes: [#"{"id": "click", "title": "href url( <script>"}"#])).sourceProblem == nil)
    }

    @Test("REQ-CNV-002, REQ-CNV-003: Lays out a Blueprint diagram with its exact IDs, reading only nodes, edges and layout")
    func drawsDoor() throws {
        let drawing = try BlueprintDiagram.draw(Self.diagram(Self.door))
        #expect(drawing.ids == ["closed", "opening", "closing", "todo", "open", "obstructed"])
        #expect(drawing.document.title == "Door")
        // repoRoot and deletions are ignored.
        #expect(drawing.document.repoRoot == nil && drawing.document.nodes.count == 4)
        // Laid out: every node placed, none on top of another.
        let frames = drawing.document.nodes.map(\.frame)
        #expect(frames.allSatisfy { $0.x.isFinite && $0.y.isFinite })
        for (index, frame) in frames.enumerated() {
            #expect(!frames[(index + 1)...].contains { $0.intersects(frame) }, "\(drawing.document.nodes[index].id) overlaps")
        }
        // Positions the agent gives are kept when every node has one.
        let placed = try BlueprintDiagram.draw(
            Self.diagram(Self.source(nodes: [#"{"id": "a", "x": 40, "y": 60}"#, #"{"id": "b", "x": 400, "y": 60}"#])))
        #expect(placed.document.nodes.map(\.x) == [40, 400])
        #expect(throws: DiagramRenderer.Failure.self) { try BlueprintDiagram.draw(Self.diagram("{}")) }
    }

    @Test("REQ-CNV-003: A node's codeRef is checked as a citation, and the canvas shows only checked citations")
    func codeRefsAreCitations() throws {
        let drawing = try BlueprintDiagram.draw(
            Self.diagram(
                Self.source(nodes: [
                    #"{"id": "a", "codeRef": {"path": "x.swift", "line": 3, "endLine": 5}}"#,
                    #"{"id": "b", "codeRef": {"path": "y.swift", "line": 9}}"#,
                    #"{"id": "c", "codeRef": {"path": "z.swift", "line": 1}}"#,
                    #"{"id": "d", "codeRef": {"path": "w.swift"}}"#,
                ]),
                elements: [
                    .init(id: "b", change: .changed), .init(id: "c", citation: "z.swift:7-8"),
                    .init(id: "e", citation: "/etc/hosts:1"),
                ]))
        #expect(
            drawing.diagram.elements == [
                .init(id: "b", citation: "y.swift:9", change: .changed), .init(id: "c", citation: "z.swift:7-8"),
                .init(id: "e", citation: "/etc/hosts:1"), .init(id: "a", citation: "x.swift:3-5"),
                .init(id: "d", citation: "w.swift"),
            ])
        let codeRefs = Dictionary(uniqueKeysWithValues: drawing.document.nodes.map { ($0.id, $0.codeRef) })
        #expect(codeRefs["a"] == CodeReference(path: "x.swift", line: 3, endLine: 5))
        #expect(codeRefs["b"] == CodeReference(path: "y.swift", line: 9, endLine: 9))
        // The element's citation wins over the node's own codeRef.
        #expect(codeRefs["c"] == CodeReference(path: "z.swift", line: 7, endLine: 8))
        // A codeRef without lines isn't a citation that can be checked, so it isn't shown.
        #expect(codeRefs["d"] == .some(nil))
    }

    @Test("REQ-CNV-003, REQ-CNV-004: Grounds a Blueprint diagram against the checkout and diff by its exact IDs")
    func grounding() throws {
        let checkout = try DiagramTests.checkout()
        defer { try? FileManager.default.removeItem(at: checkout) }
        let drawing = try BlueprintDiagram.draw(
            Self.diagram(
                Self.door,
                elements: [
                    .init(id: "closed", citation: "Sources/Door.swift:2", change: .unchanged),
                    .init(id: "obstructed", citation: "Sources/Door.swift:15-16", change: .added),
                    .init(id: "open", citation: "Sources/Door.swift:7", change: .changed),
                    .init(id: "edge0", citation: "Sources/Door.swift:7"),
                ]))
        let findings = DiagramGrounding.check(
            drawing.diagram, checkout: checkout, files: DiagramTests.diff, renderedIDs: drawing.ids)
        let byID = Dictionary(uniqueKeysWithValues: findings.map { ($0.id, $0.problems) })
        #expect(byID["closed"] == [] && byID["obstructed"] == [])
        #expect(byID["open"] == ["is marked changed but the PR doesn't change Sources/Door.swift:7"])
        // Mermaid's edge numbering means nothing here.
        #expect(byID["edge0"] == ["isn't in the drawn diagram"])
        // The note cites a line the PR adds through its codeRef, with no change mark.
        #expect(byID["todo"] == ["cites lines the PR changes but isn't marked as changed"])
    }

    @Test("REQ-CNV-004: Marks changes on the native canvas, with flags winning the badge")
    func annotations() throws {
        let drawing = try BlueprintDiagram.draw(
            Self.diagram(
                Self.door,
                elements: [
                    .init(id: "closed", citation: "Sources/Door.swift:2", change: .unchanged),
                    .init(id: "opening", citation: "Sources/Door.swift:3", change: .changed),
                    .init(id: "closing", citation: "Sources/Door.swift:4", change: .removed),
                    .init(id: "obstructed", citation: "Sources/Door.swift:15-16", change: .added),
                    .init(id: "open", citation: "Sources/Door.swift:7", change: .added),
                    .init(id: "ghost", change: .added),
                ]))
        let drawn = AgentDiagram(
            diagram: drawing.diagram, commit: "abc", svg: "", blueprintDocument: drawing.document,
            findings: [
                ElementFinding(id: "open", problems: ["is marked added but the PR doesn't change Sources/Door.swift:7"]),
                ElementFinding(id: "obstructed", problems: []),
            ])
        let marks = BlueprintDiagram.annotations(for: drawn, in: drawing.document)
        #expect(Set(marks.nodes.keys) == ["opening", "closing"])
        #expect(Set(marks.edges.keys) == ["obstructed", "open"])
        #expect(marks.nodes["opening"]?.badgeText == "~changed")
        let removed = try #require(marks.nodes["closing"])
        #expect(removed.badgeText == "-removed" && removed.dashed && removed.opacity < 1)
        #expect(marks.edges["obstructed"]?.badgeText == "+added" && marks.edges["obstructed"]?.warningColor == nil)
        let flagged = try #require(marks.edges["open"])
        #expect(flagged.badgeText == "flagged" && flagged.warningColor != nil && flagged.outlineColor != nil)
    }

    @Test("REQ-CNV-001: Conversations saved before Blueprint still load, and Blueprint diagrams are kept")
    func savedDiagrams() throws {
        let drawing = try BlueprintDiagram.draw(Self.diagram(Self.door))
        let drawn = AgentDiagram(
            diagram: drawing.diagram, commit: "abc", svg: "", blueprintDocument: drawing.document, findings: [])
        let decoded = try JSONDecoder().decode(AgentDiagram.self, from: JSONEncoder().encode(drawn))
        #expect(decoded == drawn && decoded.blueprintDocument == drawing.document)

        let mermaid = AgentDiagram(
            diagram: Diagram(title: "Door", format: .mermaid, source: "stateDiagram-v2\n a --> b"), commit: "abc",
            svg: "<svg/>", findings: [])
        var saved = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(mermaid)) as? [String: Any])
        #expect(saved["blueprintDocument"] == nil)
        saved.removeValue(forKey: "blueprintDocument")
        let old = try JSONDecoder().decode(AgentDiagram.self, from: JSONSerialization.data(withJSONObject: saved))
        #expect(old == mermaid && old.blueprintDocument == nil)
    }

    @Test("REQ-CNV-002: Lays out the largest diagram allowed in under a second, with every layout")
    func largestDiagram() throws {
        let nodes = (0..<BlueprintDiagram.maxNodes).map { #"{"id": "n\#($0)", "title": "State \#($0)"}"# }
        let edges = (0..<BlueprintDiagram.maxEdges).map { index in
            #"{"id": "e\#(index)", "fromNode": "n\#(index % BlueprintDiagram.maxNodes)", "toNode": "n\#((index * 7 + 1) % BlueprintDiagram.maxNodes)"}"#
        }
        for algorithm in LayoutAlgorithm.allCases {
            let source = Self.source(nodes: nodes, edges: edges, extra: #", "layout": {"algorithm": "\#(algorithm.rawValue)"}"#)
            let start = ContinuousClock.now
            let drawing = try BlueprintDiagram.draw(Self.diagram(source))
            let elapsed = ContinuousClock.now - start
            #expect(drawing.ids.count == BlueprintDiagram.maxNodes + BlueprintDiagram.maxEdges)
            #expect(elapsed < .seconds(1), "\(algorithm): \(elapsed)")
        }
    }
}
