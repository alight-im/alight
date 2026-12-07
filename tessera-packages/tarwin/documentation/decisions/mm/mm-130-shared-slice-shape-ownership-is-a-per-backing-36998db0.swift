import DocKit

/// DocKit conversion of `MM-130` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-130 — Shared-slice shape ownership is a per-backing-page count of alias entries, independent…", path: "tarwin/decisions/mm/mm-130-shared-slice-shape-ownership-is-a-per-backing-36998db0")
enum DecisionMM130SharedSliceShapeOwnershipIsA36998DB0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Shared-slice shape ownership is a per-backing-page count of alias entries, independent of resident backing state. Slice creation and destruction update it with the existing parent lifetime count, backing replacement preserves it across decommit and volatile discard, and copy-on-write clones never copy it. Resize checks only the removed pages of the object being resized rather than scanning every object and page.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Shared windows continue to exist whether their target page is resident, decommitted or discarded, so reverse ownership cannot be stored as transient backing contents. Tarwin's performance rule forbids resize operations whose cost grows with unrelated objects; per-entry counts keep validation proportional to the truncation range while preserving exact live-window blocking.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1061, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
