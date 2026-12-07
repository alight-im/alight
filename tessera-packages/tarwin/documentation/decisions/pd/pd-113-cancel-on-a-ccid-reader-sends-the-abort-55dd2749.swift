import DocKit

/// DocKit conversion of `PD-113` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-113 — cancel on a CCID reader sends the ABORT class request and then the bulk Abort message…", path: "tarwin/decisions/pd/pd-113-cancel-on-a-ccid-reader-sends-the-abort-55dd2749")
enum DecisionPD113CancelOnACcidReaderSends55DD2749 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        `cancel` on a CCID reader sends the ABORT class request and then the bulk Abort message with the same sequence number, takes the card's power (IccPowerOff) and ends the exchange with `cancelled`: what the card did with the command is unknown, so its state is not trusted. A reader that stalls ABORT is waited for until the command's own answer, and the exchange still ends `cancelled` without power. Suspend is refused while any slot has an operation; resume asks every slot again. Not written: character-level readers, PIN pad (Secure), Escape, Mechanical, clock and data rate commands.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2609, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
