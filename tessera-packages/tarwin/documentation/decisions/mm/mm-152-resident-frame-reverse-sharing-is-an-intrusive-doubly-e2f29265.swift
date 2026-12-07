import DocKit

/// DocKit conversion of `MM-152` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-152 — Resident-frame reverse sharing is an intrusive doubly linked list of backing entries…", path: "tarwin/decisions/mm/mm-152-resident-frame-reverse-sharing-is-an-intrusive-doubly-e2f29265")
enum DecisionMM152ResidentFrameReverseSharingIsAnE2F29265 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Resident-frame reverse sharing is an intrusive doubly linked list of backing entries, threaded through fixed entry metadata with each frame's head in its fixed page slot. Contiguous copy-on-write retargeting walks exactly that list, validates the contiguous owner and reference count, and publishes the visit count as conformance evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.3 requires contiguous memory to preserve physical placement across copy-on-write, while Tarwin's performance rule forbids retargeting cost proportional to unrelated objects or pages. §8.2 forbids implicit allocation, so reverse links live in the caller-owned page entries and frame slots. Write-through aliases are excluded because they are not independent COW references; backing entries are the exact ownership boundary.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1241, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
