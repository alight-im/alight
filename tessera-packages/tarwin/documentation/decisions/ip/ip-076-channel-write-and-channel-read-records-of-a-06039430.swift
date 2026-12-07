import DocKit

/// DocKit conversion of `IP-076` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-076 — Channel.write and Channel.read records of a port's submission ring are carried out in…", path: "tarwin/decisions/ip/ip-076-channel-write-and-channel-read-records-of-a-06039430")
enum DecisionIP076ChannelWriteAndChannelReadRecords06039430 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Channel.write` and `Channel.read` records of a port's submission ring are carried out in the native kernel by `KernelRingPortContext` (`tarwin-ipc/kernel`), the `Port.enter` context of a kernel with channels. The ring turn, which holds the caller's handle table and the port, only proves the handle (existence, type, right), reserves the operation's completion and parks its operands with the reservation (`CompletionPort.deferWork`, in the pending slot's unused result lanes). After the turn's locks are dropped the entering thread drains the port's parked operations, one drainer at a time and oldest first (`takeDeferred`): each pins or captures its user memory through the same `ChannelUserInput`/`ChannelUserOutput` the calls use, then is carried out and finished under the handle table, the channel pair and the port, in that order, only if it is still live (`isLive`); one cancelled meanwhile completes as Cancelled and is not carried out. An operation refused before it reaches a channel (bad handle, wrong type, missing right) completes in the turn. A caller that may not sleep takes its turn again after draining.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §10.5 rule 2 has the kernel consume channel operations at `Port.enter`, in completion order per object, and §16.1 gives them the calls' semantics. Pinning user memory may sleep and the channel calls lock the handle table before a pair, so neither can happen inside a turn; parking in the reservation needs no storage beyond the completion slot the operation already holds, so a batch is bounded by the port's capacity and the rest waits in the ring. A single drainer keeps the order of one channel's messages equal to the submission order whichever thread entered. Checking liveness under the port's lock, inside the pair's, makes cancellation and execution exclusive without a second lock. `RingChannelBenchmarkTests` and `PortDeferredWorkTests` hold the cost equal at 16 and 16,384 other channels, ports and pending operations.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2537, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
