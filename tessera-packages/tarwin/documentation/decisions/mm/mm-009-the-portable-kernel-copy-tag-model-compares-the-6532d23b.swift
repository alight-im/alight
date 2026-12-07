import DocKit

/// DocKit conversion of `MM-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-009 — The portable kernel-copy tag model compares the pointer's logical tag with every…", path: "tarwin/decisions/mm/mm-009-the-portable-kernel-copy-tag-model-compares-the-6532d23b")
enum DecisionMM009ThePortableKernelCopyTagModel6532D23B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The portable kernel-copy tag model compares the pointer's logical tag with every touched 16-byte granule before copying; architecture code supplies each granule's hardware memory tag. Development builds select synchronous user checking even when otherwise classed as applications.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.11 requires checked kernel accesses to user memory but leaves hardware tag instructions and per-granule storage to the architecture layer. Pre-copy validation avoids partially publishing data after a known tag fault.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 600, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
