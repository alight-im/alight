import DocKit

/// DocKit conversion of `LD-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-017 — Plan PT_GNU_RELRO sealing only for pages whose every byte is covered by non-overlapping…", path: "tarwin/decisions/ld/ld-017-plan-pt-gnu-relro-sealing-only-for-pages-e2983b4c")
enum DecisionLD017PlanPtGnuRelroSealingOnlyE2983B4C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Plan PT_GNU_RELRO sealing only for pages whose every byte is covered by non-overlapping validated ranges in initially writable loads; reject partial coverage rather than rounding either direction.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        ELF supplies byte ranges while memory protection is page-granular. Section 7.2 requires relocated data to become read-only but does not state how interior partial pages are laid out. Exact full-page coverage is the only sealable case that neither seals unrelated bytes nor leaves RELRO writable.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 540, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
