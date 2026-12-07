import DocKit

/// DocKit conversion of `PD-100` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-100 — An abort discards the bytes waiting either way and the client's queued records (a drain…", path: "tarwin/decisions/pd/pd-100-an-abort-discards-the-bytes-waiting-either-way-7893432e")
enum DecisionPD100AnAbortDiscardsTheBytesWaiting7893432E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        An abort discards the bytes waiting either way and the client's queued records (a `drain` among them is answered `aborted`), cancels both bulk endpoints, waits until both cancels and every transfer in flight have completed, sends the printer class's SOFT_RESET, then puts `restarted` on the stream and receives again. A printer that stalls SOFT_RESET is treated as reset: nothing of the exchange is on the bus any more. Records the client wrote before the driver put `restarted` on the stream are discarded as part of the exchange given up. No CLEAR_FEATURE(ENDPOINT_HALT) follows the reset: the endpoints are not halted, and clearing would reset the device's data toggle alone.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2596, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
