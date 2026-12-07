import DocKit

/// DocKit conversion of `EX-159` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-159 — Stream.lost(stream, count, flags) is how the device end reports a gap: count is added…", path: "tarwin/decisions/ex/ex-159-stream-lost-stream-count-flags-is-how-the-584a6fd9")
enum DecisionEX159StreamLostStreamCountFlagsIs584A6FD9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Stream.lost(stream, count, flags)` is how the device end reports a gap: `count` is added to the stream's `dropped`, the client end raises `OVERRUN`, and the next slot completion that is not `Cancelled` carries `Overrun` (input) or `Underrun` (output) with the slot still returned, which clears the signal. Bit 0 of `flags` puts the slots the device held back in the queue in their enqueue order, for a restarted driver (section 19.6): no request fails. `Stream.complete` may itself report `Overrun` (73) or `Underrun` (74) for one buffer; any other status is `InvalidArgument`. `StreamInfo.latency` is the time the kernel measured from the enqueue of the last successfully completed slot to its completion; `underruns` counts reported underruns.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 19.6 step 4 has streams "report the gap with OVERRUN" and step 2 keeps outstanding requests in order; LibTessera puts the error in the completion "with the slot still returned". The device knows the gap and the kernel owns the signal and the counters, so the report is a call. LibTessera does not define how latency is measured; the kernel can measure only what crosses it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 949, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
