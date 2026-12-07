import DocKit

/// DocKit conversion of `PD-117` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-117 — Input lines on bridges.", path: "tarwin/decisions/pd/pd-117-input-lines-on-bridges-ftdi-the-two-status-e1785b8a")
enum DecisionPD117InputLinesOnBridgesFtdiTheE1785B8A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Input lines on bridges. FTDI: the two status bytes heading every packet are removed from the byte stream and compared with the last; DSR and carrier are levels, ring is reported on its rising edge, overrun, parity, framing and break are reported once per packet that carries them, after that packet's bytes. CH34x: the same from its interrupt endpoint's status packet. CP210x: `reportsSignals` is false, since the chip reports its lines only when polled and the driver does not poll. (DeviceKit.md 11.2)
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2613, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
