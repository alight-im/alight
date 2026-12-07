import DocKit

/// DocKit conversion of `PN-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-006 — The record's register payload for a CPU is one status byte followed by the architecture's register bytes.", path: "tarwin/decisions/pn/pn-006-the-record-s-register-payload-for-a-cpu-d37d466f")
enum DecisionPN006TheRecordSRegisterPayloadForD37D466F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The record's register payload for a CPU is one status byte followed by the architecture's register bytes. The status byte is the stop source (1 panicking, 2 stop interrupt, 3 NMI or pseudo-NMI, 4 concurrent panic), `0xFE` for an offline CPU and `0xFF` for a CPU that could not be stopped.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §28.4 requires "registers of every CPU". A CPU that cannot be stopped has none to give; an explicit marker keeps the record complete and says which CPUs are missing, which for a lockup is the most useful fact in it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2770, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
