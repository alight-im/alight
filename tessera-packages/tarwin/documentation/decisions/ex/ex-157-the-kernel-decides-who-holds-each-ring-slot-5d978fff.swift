import DocKit

/// DocKit conversion of `EX-157` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-157 — The kernel decides who holds each ring slot.", path: "tarwin/decisions/ex/ex-157-the-kernel-decides-who-holds-each-ring-slot-5d978fff")
enum DecisionEX157TheKernelDecidesWhoHoldsEach5D978FFF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel decides who holds each ring slot. A slot is in the client's hands, enqueued, in the device's hands, or returned. `Stream.enqueue` takes a slot only from the client's hands (`BadState` otherwise, `OutOfRange` past the ring) in any state but a pending reconfiguration; an input stream's enqueue needs Read on the client end and an output stream's Write. `Stream.next` hands the device the oldest enqueued slot, only while the stream is Running; `Stream.complete` returns only a slot the device holds. `Stream.next` writes a 112-byte event: the kind in the low half of word 0 (1 slot, 2 state, 4 flush, 5 reconfigure) and the slot index in the high half, the sequence in word 1, then from offset 16 the `StreamPacket`, the new state or the `StreamDescriptor`. State changes are handed before reconfiguration and flush requests, and those before slots. An event that cannot be written to the caller is the next one again.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera's ownership rule ("the app enqueues ... the completion says it was consumed/filled") is only a rule if something enforces it; the kernel is the only party both ends trust. Handing slots only while Running makes `Stream.start` mean what it says without trusting the device.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 947, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
