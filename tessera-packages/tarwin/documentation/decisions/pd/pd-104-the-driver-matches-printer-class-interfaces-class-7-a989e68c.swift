import DocKit

/// DocKit conversion of `PD-104` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-104 — The driver matches printer class interfaces (class 7, subclass 1, score 400) and, in…", path: "tarwin/decisions/pd/pd-104-the-driver-matches-printer-class-interfaces-class-7-a989e68c")
enum DecisionPD104TheDriverMatchesPrinterClassInterfacesA989E68C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        The driver matches printer class interfaces (class 7, subclass 1, score 400) and, in `start`, uses the first setting with protocol 4 and a bulk endpoint each way, selecting it when the interface has more than one setting. An interface with no such setting gets no driver: the older protocols need a driver per printer language, which Tessera does not have. The IPP over USB capabilities descriptor (type 0x21) is not read.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2600, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
