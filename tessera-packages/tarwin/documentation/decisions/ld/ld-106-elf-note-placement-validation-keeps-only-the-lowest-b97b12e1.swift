import DocKit

/// DocKit conversion of `LD-106` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-106 — ELF note placement validation keeps only the lowest PT_NOTE file offset while scanning…", path: "tarwin/decisions/ld/ld-106-elf-note-placement-validation-keeps-only-the-lowest-b97b12e1")
enum DecisionLD106ElfNotePlacementValidationKeepsOnlyB97B12E1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        ELF note placement validation keeps only the lowest PT_NOTE file offset while scanning program headers; because every note must start after the final rounded PT_LOAD file page, that minimum proves the whole set. Native signing-message preflight accounts the four fixed transcript fields explicitly in their wire order rather than building a temporary range table.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §7.2 makes image validation kernel code and §8.2 forbids implicit allocation. These validations need only constant state: a vector of note offsets or field descriptors would allocate proportional to input structure without adding authority or changing the accepted image format.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1458, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
