import DocKit

/// DocKit conversion of `MM-163` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-163 — Transparent large-page state is a caller-provisioned per-address-space index whose…", path: "tarwin/decisions/mm/mm-163-transparent-large-page-state-is-a-caller-provisioned-1a2bed22")
enum DecisionMM163TransparentLargePageStateIsA1A2BED22 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Transparent large-page state is a caller-provisioned per-address-space index whose slots carry payload, AVL links and free-list links. Memory management constructs an opaque promotion proof only after proving one-mapping containment, alignment, complete population and physical contiguity; the architecture/translation owner consumes that proof under the same serialized address-space operation. Partial decommit, unmap, protection change, copy-on-write or backing retarget splits every overlapping promoted extent through a predecessor walk proportional to tree depth plus the extents actually split. Tracker removal is the policy half of the split; the same serialized owner performs page-table replacement and invalidation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.2 requires transparent large pages to be used only when fully populated and contiguous and requires the kernel to split and merge them as needed. It does not prescribe page-table software state. An exact base-address index is required because a large machine may have many promoted extents while a one-page mutation must never scan unrelated translations; the proof type makes the §13.2 population/contiguity precondition explicit at the package boundary rather than leaving a boolean whose evidence can be detached or forged by another package.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1252, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
