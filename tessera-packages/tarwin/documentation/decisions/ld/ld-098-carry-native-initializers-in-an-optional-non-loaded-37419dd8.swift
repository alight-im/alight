import DocKit

/// DocKit conversion of `LD-098` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-098 — Carry native initializers in an optional non-loaded SHT_PROGBITS .tirinit section.", path: "tarwin/decisions/ld/ld-098-carry-native-initializers-in-an-optional-non-loaded-37419dd8")
enum DecisionLD098CarryNativeInitializersInAnOptional37419DD8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Carry native initializers in an optional non-loaded SHT_PROGBITS `.tirinit` section. Version 1 is ASCII `TINI`, a nonzero record count and tightly packed 20-byte records of image RVA, nonzero type tag, priority and original TVISA global function index, already in strictly ascending `(priority, function index)` order. The loader rejects malformed order, reserved bytes, an empty present table, or any entry that is not a validated typed local function entry; it emits no initializer until loader-record writes, RELRO sealing and trap/unwind registration have completed. Images with no initializers omit the section.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §7.2 requires the loader to run initializers in priority order, while TVISA §18.2 does not name a native representation for the initializer list it preserves from the TVISA image. A signed non-loaded metadata section keeps invocation metadata out of writable memory, carries the tie-breaking function index the native ordering rule requires, and lets the kernel validate the target with the same typed-entry discipline as every other indirect code target.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1450, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
