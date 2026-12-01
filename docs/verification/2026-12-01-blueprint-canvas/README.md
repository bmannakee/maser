# Verification record: Blueprint diagrams on the canvas, 2026-12-01

What was checked on the agent's new `blueprint` diagram format: maser checks the source, lays it out with the
Blueprint library (1.3.1), grounds it by its exact IDs, and draws it natively on the canvas (REQ-CNV-001 to
REQ-CNV-004, HAZ-24, HAZ-18, RC-28, RC-29).

- **Software:** branch `blueprint-canvas`, from main at `fd1cf8e` (0.1.2), with `flexible-native-canvas` 1.3.1.
- **Environment:** a Mac with macOS 27.0.1 and Xcode 27.1. Not macOS 26.
- **How:** `scripts/check` (unit tests and traceability), a universal release build, `scripts/check-ui` (all 32
  scenarios), and a screen capture during `canvas-shows-blueprint`.
- **Performed by:** Claude Code (agent), at the user's request.

## Summary

| # | Check | Result | Led to |
| --- | --- | --- | --- |
| V1 | Refusing Blueprint source the canvas can't draw safely | Bad JSON, no nodes, too many nodes, repeated IDs, edges to missing nodes, parent loops, and out-of-range positions, sizes and spacing are each refused with a sentence for the agent. | REQ-CNV-002 |
| V2 | Laying out the largest diagram allowed | 200 nodes and 400 edges, with each of the five layouts, took 0.62 s in all in a debug build. | REQ-CNV-002 |
| V3 | Grounding by exact IDs, and `codeRef` as a citation | The door diagram's findings came out as for Mermaid; a Mermaid-style `edge0` is flagged as not drawn, and a note citing added lines only through its `codeRef` is flagged as unmarked. | REQ-CNV-003, REQ-CNV-004 |
| V4 | A universal release build with Blueprint | `swift build -c release --arch arm64 --arch x86_64` succeeded. | REQ-CNV-002 |
| V5 | All UI scenarios | 32 of 32 passed, including `canvas-shows-blueprint`, and the earlier `queue-two-hosts` and `file-filter`. | REQ-CNV-002, REQ-CNV-003, REQ-CNV-004 |
| V6 | The native canvas on screen | The diagram is drawn, the flagged node has its halo and badge, and `j` selects and centers the element; the flagged edge's mark is barely visible (anomaly A1). | REQ-CNV-002, REQ-CNV-004 |
| V7 | The branch build, by the user | The user ran `swift run Maser` from the branch and reported "it all looks good" (review on PR #82: "LGTM"). | REQ-CNV-001, REQ-CNV-003 |

## Not checked

- **Which interactions the user tried in V7** wasn't recorded: light mode, panning and zooming, clicking to select,
  double-clicking or ⌘-clicking to open lines, and keys after clicking the canvas were all asked for, and the user
  reported only that it all looked good. The scenarios press keys but don't click.
- **A real agent drawing one.** The tool description is new and untried with a model, and the evaluation
  (REQ-AGT-012) has no Blueprint cases, so HAZ-18's estimate rests on Mermaid only.
- **macOS 26 and its SDK**, the signed and notarized app (Metal shaders are compiled at run time from source), and
  Macs without a Metal device, where Blueprint stops the app.
- **Blueprint's own correctness** beyond what V1 to V3 exercise: its renderer and layouts are SOUP here (see the
  software development plan).

## Anomalies

- **A1: a flagged edge is hard to see.** In V6 the `obstructed` edge, marked added and flagged, shows only a faint red
  tint on its last segment and arrowhead: no badge, no halo, and no visible added outline. Nodes show both. The
  element list still lists the flag, so it isn't hidden, but on the canvas a flagged transition is easy to miss, which
  weakens RC-29 for edges (HAZ-18). The fix belongs in Blueprint's edge annotations, or in maser by marking the edge's
  label; not fixed here.

## Details

### V1: source checks

`BlueprintDiagramTests.sourceProblems` gives one source per check, and confirms each is refused with the expected
sentence. Words Mermaid's check refuses (`click`, `href`, `url(`, `<script>`) are accepted in a Blueprint node, because
there they are only text drawn by Metal. `BlueprintDiagramTests.drawsDoor` confirms that `repoRoot` and `deleteNodeIds`
in the source are ignored, that every node is placed with no two overlapping, and that positions the agent gives for
every node are kept.

### V2: layout time

`BlueprintDiagramTests.largestDiagram` builds 200 nodes and 400 edges and lays them out with `hierarchical`, `ladder`,
`stateMachine`, `grid` and `force`, each under a second. Layout runs on the main actor when the agent draws, so this
bounds how long the window can stall.

### V3: grounding

`BlueprintDiagramTests.grounding` runs `DiagramGrounding.check` on the door from `DiagramTests`, with the drawn IDs
taken from the document rather than scraped from SVG. `.codeRefsAreCitations`: a node's `codeRef` becomes its
element's citation when the element has none, or a new element when the node isn't listed; the element's citation wins
when both are given; and the node's `codeRef` is then set to the checked citation, or removed if it doesn't parse, so the
canvas never shows a reference the check didn't read. `.annotations` maps the marks to Blueprint annotations, with a
flag taking the badge. `.savedDiagrams` confirms that conversations saved before this change still load.

### V4: release build

The universal release build compiles Blueprint for both architectures. The app wasn't bundled, signed or run.

### V5: UI scenarios

`scripts/check-ui` passed all 32. `canvas-shows-blueprint` has the fake agent draw the door as Blueprint, and checks that
no SVG is kept, the document has 4 nodes and 3 edges, the elements are `closed`, `obstructed` and `readme` (the last
from its `codeRef`), `obstructed` and `readme` are flagged, and `j` moves through the elements with the canvas
showing. The scenario's own snapshot uses `cacheDisplay`, which doesn't capture Metal, so it shows the canvas blank.

### V6: on screen

The scenario was run again while `screencapture` took the screen once a second. [canvas.png](canvas.png) is the frame
after the first `j`, cropped to the canvas: dark theme, `stateMachine` layout, `readme` with its red halo, `flagged`
badge and `COMMENT-TEST.md:3` reference, and `closed` selected and centered, in step with the list. See A1 for the edge.

### V7: by the user

The user ran the branch build (`swift run Maser`, which exited normally) with their own config and PRs, after being
asked to try clicking, double-clicking and ⌘-clicking elements, panning and zooming, keys after clicking the canvas,
and light mode. They reported that it all looks good and approved the PR. Their exact checks weren't listed.
