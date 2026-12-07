import DocKit

/// DocKit conversion of `EX-161` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-161 — Stream.reconfigure is accepted only while the stream is not Running and every slot is…", path: "tarwin/decisions/ex/ex-161-stream-reconfigure-is-accepted-only-while-the-stream-3ccb359b")
enum DecisionEX161StreamReconfigureIsAcceptedOnlyWhile3CCB359B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Stream.reconfigure` is accepted only while the stream is not Running and every slot is in the client's hands (`BadState`). The device end is handed the wanted descriptor and answers with `Stream.configure`: a zero status with a descriptor of the same class and a new ring, after which the stream is Configured, the old ring's references are released and the completion carries the buffer size in `result1` and the count in `aux`, as `Stream.open` does; or a LibTessera error code, which fails the client's call and leaves the stream as it was. Until the answer, enqueue, start, stop, buffer and a second reconfigure are `BadState`. A ring has 2 to 32 slots and a nonzero slot size; each buffer is a Memory handle the creator holds with Transfer, Read and Map, and Write for an output stream, that the Memory owner accepts for the slot size (`StreamCallMachine.streamBuffer`). `Stream.buffer` installs the slot's Memory with Map and Read, and Write for an output stream, and nothing else.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera says "Only while stopped; buffers are reallocated and Stream.buffer must be called again" and leaves the negotiation to the producer; only the producer knows whether the hardware takes the format. The buffer rights are LibTessera's ("mappable; Read for input streams, Read|Write for output"); without Duplicate or Transfer the slot's memory cannot be handed on by the client.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 951, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
