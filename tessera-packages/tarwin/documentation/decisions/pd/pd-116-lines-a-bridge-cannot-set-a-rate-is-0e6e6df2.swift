import DocKit

/// DocKit conversion of `PD-116` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-116 — Lines a bridge cannot set.", path: "tarwin/decisions/pd/pd-116-lines-a-bridge-cannot-set-a-rate-is-0e6e6df2")
enum DecisionPD116LinesABridgeCannotSetA0E6E6DF2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Lines a bridge cannot set. A rate is set when the chip's nearest divisor is within 3% of it (what an asynchronous receiver tolerates with margin) and refused as `unsupported` otherwise, never rounded silently; a framing the chip lacks (FTDI below 7 data bits, CH34x 1.5 stop bits) is refused the same way, and a CP210x's own refusal (a stall) is passed on as `unsupported`. After bring-up every bridge is at 9600 8N1 with DTR and RTS low, as the port's state says, since the chips cannot all be asked for their line. `sendBreak` is `unsupported` on bridges: their break is a level, and the driver has no timer to hold it for the asked time. (DeviceKit.md 11.2)
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2612, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
