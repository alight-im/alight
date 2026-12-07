import DocKit

/// DocKit conversion of `LT-032` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-032 — A process reads the counter of section 17.1 through ArchitecturalCounter, whose one…", path: "tarwin/decisions/lt/lt-032-a-process-reads-the-counter-of-section-17-e2ac83c5")
enum DecisionLT032AProcessReadsTheCounterOfE2AC83C5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A process reads the counter of section 17.1 through `ArchitecturalCounter`, whose one instruction is the assembly routine `libtessera_tarwin_counter` in the target `LibTesseraCounter`: `isb` then `mrs x0, cntvct_el0` on aarch64, `lfence` then `rdtsc` on x64, `rdtime a0` on rv64. `TimePage(page:)` uses it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Swift has no way to emit the instruction, and the time page's sequence check needs the read ordered after the loads before it (`tarwin-time`'s `TimePageReader`), which `isb` and `lfence` give; a CSR read is not reordered. Until now only tests conformed to `CounterSource`, so no process could read a clock from the page. The routine is linked into LibTessera's image like the generated gate.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2204, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
