import DocKit

/// DocKit conversion of `PN-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-005 — Each CPU captures its own registers and backtrace into its own slot of a pinned capture…", path: "tarwin/decisions/pn/pn-005-each-cpu-captures-its-own-registers-and-backtrace-ce73312f")
enum DecisionPN005EachCpuCapturesItsOwnRegistersCE73312F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Each CPU captures its own registers and backtrace into its own slot of a pinned capture area and publishes the slot with one compare-and-exchange. The panicking CPU seals every unpublished slot before reading any, so a late answer cannot change the record. A slot is written at most once.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A stopped CPU's registers can only be read by that CPU, and the panic path may take no lock. The seal makes the record's contents a fixed snapshot without waiting forever.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2769, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
