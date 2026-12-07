import DocKit

/// DocKit conversion of `FZ-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-007 — The packet harness recomputes Internet checksums, header lengths and fragment fields…", path: "tarwin/decisions/fz/fz-007-the-packet-harness-recomputes-internet-checksums-header-2e9319f4")
enum DecisionFZ007ThePacketHarnessRecomputesInternetChecksums2E9319F4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The packet harness recomputes Internet checksums, header lengths and fragment fields with its own arithmetic and may repair the checksums of a mutated packet before delivery, so mutations reach the parsers behind the checksum; reassembly is checked by splitting a payload itself, delivering the pieces in an input-chosen order with repeats, and comparing the result byte for byte.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec names the packet paths that must refuse malformed traffic but not how a fuzzer gets past a checksum; a harness that never repairs checksums only ever tests the checksum.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2306, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
