import DocKit

/// DocKit conversion of `AA-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-012 — TTBR0 user-root publication carries the machine-wide translation-context ASID in bits…", path: "tarwin/decisions/aa/aa-012-ttbr0-user-root-publication-carries-the-machine-wide-e8934051")
enum DecisionAA012Ttbr0UserRootPublicationCarriesTheE8934051 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TTBR0 user-root publication carries the machine-wide translation-context ASID in bits [63:48], validated against the 8- or 16-bit hardware width, with CnP clear. ASID-aware switch entries retain translations; the old untagged switch symbols remain only as a compatibility boundary and invalidate local lower-half translations before publication because every process would otherwise share ASID zero.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.3 requires translation-context IDs so address-space switches do not flush the TLB. ASID allocation and release invalidation are scheduler-owned because only the scheduler knows process lifetime and cross-core residency; the architecture package validates encoding and chooses the correct switch primitive. CnP requires separate machine-wide proof and is therefore not silently enabled.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1469, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
