import DocKit

/// DocKit conversion of `LD-060` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-060 — Validate the container structure of the native dynamic symbol table whenever either…", path: "tarwin/decisions/ld/ld-060-validate-the-container-structure-of-the-native-dynamic-acb5956d")
enum DecisionLD060ValidateTheContainerStructureOfTheACB5956D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate the container structure of the native dynamic symbol table whenever either `.dynsym` or `.dynstr` is present: the sections are a pair, `.dynsym` is SHT_DYNSYM with 24-byte entries, eight-byte alignment, its linked `.dynstr` SHT_STRTAB and first nonlocal index 1, the initial symbol is zero, every later symbol is a global function with default visibility, a valid nonzero section index and a nonempty NUL-terminated name in the bounded string table. Entry target and type-tag validation remain part of export binding.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA §6.3 puts exported RIDL functions in the native dynamic symbol table and excludes local or package-internal linkage from it. Accepting a malformed table or string table as structurally valid lets signed bytes outside the ELF/TVISA export representation ride in an admitted image even when early binding does not query them.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1040, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
