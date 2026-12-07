import DocKit

/// DocKit conversion of `LD-058` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-058 — Require an SHF_ALLOC section found through the loader’s read-only metadata lookup to…", path: "tarwin/decisions/ld/ld-058-require-an-shf-alloc-section-found-through-the-220ece33")
enum DecisionLD058RequireAnShfAllocSectionFound220ECE33 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Require an SHF_ALLOC section found through the loader’s read-only metadata lookup to correspond exactly between file offset and RVA inside a read-only PT_LOAD. A flag-zero section remains non-loaded metadata, and overlap with writable or executable segments remains invalid.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        IMAGE-WIRE permits `.tirload` only as SHT_PROGBITS with flags zero or SHF_ALLOC read-only and never in writable or executable segments. ELF SHF_ALLOC means the section occupies process memory, which only a PT_LOAD can supply; accepting an allocated section with no matching read-only load admits a section layout that cannot represent the declared memory bytes. The same containment is the natural ELF meaning of the loaded read-only TVISA metadata sections.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1038, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
