import DocKit

/// DocKit conversion of `AC-043` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-043 — The guest's System calls cases also compose the channel calls (ChannelCreateCalls…", path: "tarwin/decisions/ac/ac-043-the-guest-s-system-calls-cases-also-compose-d214a558")
enum DecisionAC043TheGuestSSystemCallsCasesD214A558 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The guest's System calls cases also compose the channel calls (`ChannelCreateCalls`, `ChannelWriteCalls`, `ChannelReceiveCalls`: `Channel.create`, `write`, `read`, `peek`) over `KernelChannelContext` and a `KernelChannelSpace` of the image, and run the handle calls over the same context so a close that releases a channel end is carried out before the call returns. The image has no memory manager under its user block, so the write provider is given `ChannelWriteNoPageTransfers` and every message is copied into its queue; a write's names and bytes are captured out of the user block before any lock is taken. `Channel.call`, `Service.receive` and `Service.reply` stay `not-composed`: they need `KernelServiceContext`'s direct switch between threads, which the case's one-processor recording machine does not model. The object space and the port, timer and channel spaces take their grace periods from the object space's one read epoch, one at a time, so the case's settle step drives all four in turn until none has anything waiting on the epoch; driving one to completion before the next leaves a grace period in flight that blocks the others.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 34.1 wants every call entered with valid and invalid arguments; the channel calls needed only a space the image can pool. The spec does not say how a kernel schedules reclamation among users of one epoch; a real kernel calls each `reclaim` from its tick, which the case's loop stands in for.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2244, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
