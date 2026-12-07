import DocKit

/// DocKit conversion of `PD-111` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-111 — Powering a card.", path: "tarwin/decisions/pd/pd-111-powering-a-card-a-reader-without-automatic-voltage-1ab4d20c")
enum DecisionPD111PoweringACardAReaderWithout1AB4D20C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Powering a card. A reader without automatic voltage selection is given its lowest voltage first (1.8 V, 3 V, 5 V) and the next when the card stays mute, so no card sees more than it needs. The driver does no PPS: on a reader that neither configures nor negotiates parameters it sends SetParameters for the protocol in force after the reset (TA2's in specific mode, else the first offered) at the default speed (TA1 only when specific mode says so); on any other reader it asks GetParameters for what the reader chose. On TPDU readers without automatic IFSD a T=1 card is told the reader's field size with S(IFS request) before the first command; a card that does not answer it after `retryLimit` tries is left without power.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2607, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
