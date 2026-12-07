import DocKit

/// DocKit conversion of `LD-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-015 — Carry native initializers in the optional non-loaded signed .tirinit section defined by…", path: "tarwin/decisions/ld/ld-015-carry-native-initializers-in-the-optional-non-loaded-80754900")
enum DecisionLD015CarryNativeInitializersInTheOptional80754900 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Carry native initializers in the optional non-loaded signed `.tirinit` section defined by IMAGE-WIRE: versioned fixed records of entry RVA, nonzero type tag, priority and original TVISA function index, stored in canonical strictly ascending `(priority, function index)` order and validated as local architecture entries before a sealed invocation plan exists.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA section 6.6 defines initializer function indexes and ordering, while neither TVISA section 18.2 nor Tarwin §7.3 gives their native ELF representation. Tarwin §7.2 item 5 nevertheless makes loader execution mandatory, so the producer/loader contract needs one signed, non-loaded encoding; keeping it outside PT_LOAD preserves code/data layout while making every byte part of the authenticated image.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 538, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
