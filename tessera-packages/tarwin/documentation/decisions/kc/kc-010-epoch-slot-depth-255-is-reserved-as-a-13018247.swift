import DocKit

/// DocKit conversion of `KC-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "KC-010 — Epoch slot depth 255 is reserved as a transient unvalidated enrollment rather than a reader depth.", path: "tarwin/decisions/kc/kc-010-epoch-slot-depth-255-is-reserved-as-a-13018247")
enum DecisionKC010EpochSlotDepth255IsReserved13018247 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Epoch slot depth 255 is reserved as a transient unvalidated enrollment rather than a reader depth. A first enter publishes that state, reloads the global epoch after the slot in the seq-cst order, refreshes an obsolete transitional epoch when needed, and only then converts the depth to one established reader. Nested enters use the same completion rule and may increment only established depths 1...254; scans treat a transitional slot conservatively as active at its stamped epoch.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        KC-008's publication/reload rule was necessary but not sufficient once interruption was considered: an interrupting nested enter could observe the first publication before the interrupted enter had validated it and incorrectly inherit it as an established outer reader. Depth 255 is otherwise impossible because established nesting is bounded at 254, so it provides a precise transient state without widening the slot or adding a lock. Cooperative completion avoids spinning in the interrupting enter, while conservative scanning trades bounded reclamation latency for memory safety if a CPU is permanently interrupted inside the narrow transition.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1493, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
