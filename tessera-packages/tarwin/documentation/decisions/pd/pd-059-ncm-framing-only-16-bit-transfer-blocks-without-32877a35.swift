import DocKit

/// DocKit conversion of `PD-059` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-059 — NCM framing: only 16-bit transfer blocks without frame check sequences, the format…", path: "tarwin/decisions/pd/pd-059-ncm-framing-only-16-bit-transfer-blocks-without-32877a35")
enum DecisionPD059NcmFramingOnly16BitTransfer32877A35 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        NCM framing: only 16-bit transfer blocks without frame check sequences, the format every function supports and its default, so `SET_NTB_FORMAT` and `SET_CRC_MODE` are never sent. A transmit block is the header, the frames (each placed so its payload meets `wNdpOutDivisor` and `wNdpOutPayloadRemainder`) and one pointer table at the end, aligned to `wNdpOutAlignment`, within `dwNtbOutMaxSize`, a lane and `wNtbOutMaxDatagrams`; a block below the function's largest that would end on a packet boundary is made one zero byte longer (counted in `wBlockLength`) instead of being followed by an empty packet. Every frame waiting when a lane is free goes into as few blocks as hold them; no frame is delayed to fill a block. A received block is checked whole before any frame of it is delivered (signatures, lengths, table chain bounded by the block's size, every frame inside the block and within the frame limit); a malformed block is dropped and counted. For ECM a frame is one transfer, followed by an empty transfer when it is a whole number of packets; an empty received transfer is no frame.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        NCM leaves table placement, aggregation policy and the handling of malformed blocks to the host. Sending what is waiting keeps latency at one transfer; the pad byte saves a transfer per such block.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2510, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
