import DocKit

/// DocKit conversion of `MM-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-006 — Freed small objects enter per-CPU caches only after the owning zone's quarantine…", path: "tarwin/decisions/mm/mm-006-freed-small-objects-enter-per-cpu-caches-only-8235e12d")
enum DecisionMM006FreedSmallObjectsEnterPerCpu8235E12D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Freed small objects enter per-CPU caches only after the owning zone's quarantine release; caches never steal across CPUs and flush whole lines back to their owning type/size zone.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 14 requires both per-CPU caches and non-MTE quarantine. This ordering prevents immediate type-confused reuse.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 595, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
