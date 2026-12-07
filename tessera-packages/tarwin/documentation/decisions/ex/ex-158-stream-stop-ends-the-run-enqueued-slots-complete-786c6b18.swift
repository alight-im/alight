import DocKit

/// DocKit conversion of `EX-158` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-158 — Stream.stop ends the run: enqueued slots complete with Cancelled, and a slot the device…", path: "tarwin/decisions/ex/ex-158-stream-stop-ends-the-run-enqueued-slots-complete-786c6b18")
enum DecisionEX158StreamStopEndsTheRunEnqueued786C6B18 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Stream.stop` ends the run: enqueued slots complete with `Cancelled`, and a slot the device holds completes with `Cancelled` when the device returns it. A port delivers one object's completions in submission order, so the stop's completion follows those of every slot enqueued before it, and a completed stop means the device holds no buffer of that run. `Stream.start` on a Running stream and `Stream.stop` on one that is not Running are `BadState`. `Stream.start` and `Stream.stop` accept a zero port and are then synchronous; `Stream.enqueue`, `Stream.flush` and `Stream.reconfigure` need a port (`InvalidArgument`). `Stream.flush` completes when nothing is enqueued or in the device's hands, in either direction, at once when that already holds; a second flush while one is pending is `BadState`. A port with no room for the completion refuses the submission with `OutOfMemory` and the slot stays where it was.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera says stop "returns every enqueued slot with Cancelled" and does not say when a slot the hardware is still using comes back. Returning it early would let the client enqueue a buffer the device is still writing, and would leave the device holding a slot twice. Because a failed completion's `result0` is zeroed by the port, the slot index of a failed slot completion is carried in `detail`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 948, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
