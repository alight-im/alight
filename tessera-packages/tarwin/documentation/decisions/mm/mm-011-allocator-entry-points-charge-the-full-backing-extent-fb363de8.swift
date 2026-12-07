import DocKit

/// DocKit conversion of `MM-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-011 — Allocator entry points charge the full backing extent owned by an allocation: the small…", path: "tarwin/decisions/mm/mm-011-allocator-entry-points-charge-the-full-backing-extent-fb363de8")
enum DecisionMM011AllocatorEntryPointsChargeTheFullFB363DE8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Allocator entry points charge the full backing extent owned by an allocation: the small power-of-two slab slot, or the large allocation's page-rounded payload plus both guard pages. A provisional charge is taken before backing allocation, exactly undone if publication fails, and otherwise removed only after the backing free succeeds.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 14.5 requires charging kernel memory to the job but does not define allocation granularity. Charging owned backing bytes rather than requested bytes accounts for memory unavailable to other jobs and avoids both undercharging and hidden allocator metadata in payload.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 602, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
