import DocKit

/// DocKit conversion of `PD-112` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-112 — Carrying APDUs.", path: "tarwin/decisions/pd/pd-112-carrying-apdus-t-0-tpdu-readers-the-driver-6f24da4d")
enum DecisionPD112CarryingApdusT0TpduReaders6F24DA4D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Carrying APDUs. T=0 (TPDU readers): the driver issues GET RESPONSE with the command's CLA on 61xx, for no more bytes than the command's Le, and repeats the command once with the card's length on 6Cxx; APDUs of the extended lengths are refused as `unsupported` (ENVELOPE is the client's). T=1: I-blocks no longer than the card's IFSC and the message allow, R-blocks for chaining and for blocks that arrive broken, S(WTX) answered with bBWI set to the card's multiplier, S(IFS) and S(ABORT) answered; after `retryLimit` repeats the driver sends S(RESYNCH) and ends the exchange with `cardProtocol` without sending the APDU anew, since the card may have carried it out. The T=1 CRC is read as ISO/IEC 13239's 16-bit frame check sequence, high byte first. Extended-APDU readers get wLevelParameter chaining both ways. A response longer than `responseBytes` ends the exchange and takes the card's power.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2608, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
