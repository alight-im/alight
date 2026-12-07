import DocKit

/// DocKit conversion of `TS-085` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-085 — Wait-edge mutation cascades start at the changed edge's owner rather than its waiter…", path: "tarwin/decisions/ts/ts-085-wait-edge-mutation-cascades-start-at-the-changed-48e60c3a")
enum DecisionTS085WaitEdgeMutationCascadesStartAt48E60C3A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Wait-edge mutation cascades start at the changed edge's owner rather than its waiter, so removal remains cascadeable after the edge has disappeared. `WaitPropagation.forEachPropagationUpdate` walks the deterministic forward owner chain exactly once per distinct owner, validates every owner base class before the first scheduler-visible update, and incrementally reverse-floods the union of upstream donation cones as the walk advances. Reverse-cone membership is monotone along a forward edge, so each fan-in edge is examined at most once for the whole cascade; once the monotone maximum saturates at UserInteractive no remaining fan-in can change a downstream result and flooding stops. Forward and reverse scratch links live in the fixed edge records and are cleaned even on validation failure or early termination. Cycles are emitted once rather than treated as errors.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.2 requires QoS propagation through wait-on-address, mutex, IPC and port completion, but does not specify how a mutation reaches transitive owners. Recomputing each downstream owner with an independent reverse query makes a depth-N chain quadratic and delays the farthest owners; scanning unrelated edge storage violates the kernel performance rule. Because each waiter has exactly one edge, forward ownership is deterministic and can be marked intrusively without allocation, while reverse reachability is exactly the set whose donations can affect an owner. Transactional validation prevents a partially applied propagation wave when composition supplies an invalid or unknown resident class.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1446, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
