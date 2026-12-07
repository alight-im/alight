import DocKit

/// DocKit conversion of `MM-156` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-156 — Resident compression candidates are exact intrusive members of 256 fixed access-age lists.", path: "tarwin/decisions/mm/mm-156-resident-compression-candidates-are-exact-intrusive-37b5e584")
enum DecisionMM156ResidentCompressionCandidatesAreExactIntrusive37B5E584 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Resident compression candidates are exact intrusive members of 256 fixed access-age lists. The backing entry carries the links and its list age; linking, unlinking, copy-on-write reference changes, DMA pin changes, access aging and backing restoration refresh only the affected frame through its reverse-share head. Candidate search and pressure compression walk these age lists coldest-first and publish entry-visit evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.6 requires cold anonymous pages to compress before swap under pressure, while Tarwin's performance rule forbids each pressure step or candidate query from scanning holes, shared frames, file/physical objects or other unrelated memory history. §8.2 forbids implicit allocation. The access age is already a UInt8, so 256 caller-index-owned bucket heads are a finite exact representation rather than an approximation or a scan accelerator that can miss candidates.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1245, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
