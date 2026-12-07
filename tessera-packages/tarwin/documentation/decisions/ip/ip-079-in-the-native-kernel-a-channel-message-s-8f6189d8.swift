import DocKit

/// DocKit conversion of `IP-079` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-079 — In the native kernel a channel message's copied bytes are kernel memory of the process…", path: "tarwin/decisions/ip/ip-079-in-the-native-kernel-a-channel-message-s-8f6189d8")
enum DecisionIP079InTheNativeKernelAChannel8F6189D8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        In the native kernel a channel message's copied bytes are kernel memory of the process that wrote it, from the write until the message leaves the queue (read, discarded with an unread message, or destroyed when the receiving end closes). `ChannelBufferAccounts` (`TarwinIPCChannels`) holds one account per process slot; a queue records beside each message the account it was charged to and gives the bytes back to that account. An account is named by a stamp of slot and generation, so a message that outlives its writer, or a slot reopened for another process, is never credited to the wrong process; an ended account reads zero. Work the kernel does for nobody (settling closes, deferred service work) charges nobody. Bytes moved as copy-on-write pages (section 16.1, messages of 16 KiB and more) are not charged here: those pages are memory objects and the memory manager counts them. Handle slots of a message are not counted. Accounting only reports: a write is never refused for its writer's footprint; the job's limit acts through jetsam (section 13.13). The composition adds `bytes(stamp)` to the `kernelBytes` of the memory manager's footprint. This differs from the hosted kernel (HK-005), which charges a direction's whole allocated queue storage to the one process family that can reach the receiving end.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.13 counts IPC buffers in a footprint and section 14.5 charges kernel memory to the job on whose behalf it is allocated, but neither says which process a queued message belongs to. The writer is the one whose act occupies the buffer, and what it can be charged is bounded by the queue's quota, so a peer that does not read cannot charge it without limit; charging the receiver would let any sender grow another process's footprint toward its jetsam limit. HK-005's rule needs the set of processes that can reach an end, which is found only by scanning handle tables; the native kernel may not do that on a write. The native pool's queue storage is boot-time storage of the kernel and belongs to no process, so only occupied bytes are charged. A generation in the stamp makes release exact without the exit path walking every queue the process ever wrote to.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2540, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
