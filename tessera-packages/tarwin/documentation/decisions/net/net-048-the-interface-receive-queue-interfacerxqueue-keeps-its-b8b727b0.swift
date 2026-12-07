import DocKit

/// DocKit conversion of `NET-048` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-048 — The interface receive queue (InterfaceRxQueue) keeps its indexes inside the slab it is…", path: "tarwin/decisions/net/net-048-the-interface-receive-queue-interfacerxqueue-keeps-its-b8b727b0")
enum DecisionNET048TheInterfaceReceiveQueueInterfacerxqueueKeepsB8B727B0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The interface receive queue (`InterfaceRxQueue`) keeps its indexes inside the slab it is given, as the transmit queue does (NET-045): released slots are listed, and posted buffers are found by frame id and by pin through two hash chains whose heads and links are fields of the slots. Recovery, which returns every buffer at once, is the one operation that passes over the slab. The MP_CAPABLE and MP_JOIN handshake machines (`MpHandshake.swift`) write their option into a `PacketWriter` and read the peer's from a `PacketBytes` view, comparing HMACs as `MpTruncatedMac` values; their array forms move to `LegacyArrayForms.swift`. `check-kernel-profile.sh` first compiles the modules a converted file imports (`TarwinABI`, `TarwinSyscall`, `TarwinObject`, `TarwinIPC`, `TarwinIoCompletion`, `TarwinNetWire`) under the same flags, so files that import them can enter the list; `InterfaceTx`, `RxRing` and `MpHandshake` do.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The receive queue looked for a free slot, a duplicate pin and a completion's frame by passing over every slot, on the path of every received frame, and its closure searches did not compile without allocation. Section 21.4 has one such queue per hardware ring with thousands of buffers posted; `tests/TarwinNetTests/RxRingScale.swift` checks the queue against a plain model and measures a buffer's passage with 100,000 posted. The profile check compiled converted files alone, which excluded every file touching a ring record or a frame.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1951, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
