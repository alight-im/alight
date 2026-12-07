import DocKit

/// DocKit conversion of `LD-065` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-065 — Admit exported data objects in the native dynamic symbol table while keeping their…", path: "tarwin/decisions/ld/ld-065-admit-exported-data-objects-in-the-native-dynamic-3cf9fa17")
enum DecisionLD065AdmitExportedDataObjectsInThe3CF9FA17 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Admit exported data objects in the native dynamic symbol table while keeping their representation distinct from exported functions: a non-null symbol may be either a global default-visibility function targeting a validated RX entry section or a global default-visibility object targeting `.rodata`, `.data.rel.ro`, `.data` or `.bss` with the matching ELF section type, flags, memory extent and load-segment correspondence. TLS dynamic exports remain rejected: Tarwin data-import slots resolve one process-wide address, while a TLS object has no such address. LD-060 through LD-063 are narrowed accordingly; their function-entry checks still apply to function symbols.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA §6.3 gives defined `data` items the same `exported` linkage representation as functions, and KLF-RIDL §§23-24 require data-bearing descriptor, witness-table and descriptor-size symbols. IMAGE-WIRE also defines kind-1 data imports. Treating every dynamic symbol as a function therefore rejects conforming images; treating TLS as a process-wide data import would invent an address semantics the static-TLS rules do not provide.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1045, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
