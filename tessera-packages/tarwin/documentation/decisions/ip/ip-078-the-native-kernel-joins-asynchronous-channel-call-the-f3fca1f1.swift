import DocKit

/// DocKit conversion of `IP-078` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-078 — The native kernel joins asynchronous Channel.call (the system call with a completion…", path: "tarwin/decisions/ip/ip-078-the-native-kernel-joins-asynchronous-channel-call-the-f3fca1f1")
enum DecisionIP078TheNativeKernelJoinsAsynchronousChannelF3FCA1F1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The native kernel joins asynchronous `Channel.call` (the system call with a completion port and the `channelCall` record of a submission ring) to `KernelCallSpace` through `KernelCallRouting`. Every operation on a channel pair looks, before it releases the pair's lock, for a reply at the head of an end with calls outstanding and for an end that was shut. What ends a call (its reply, a peer close, a deadline that had passed when the reply came, a cancellation) is parked on the call's completion port as deferred work; the port reads READABLE while work is owed and one sleeper is woken. A thread of the calling process that enters the port (`Port.wait`, `Port.cancel`, `Port.enter`) carries the work out with no lock held on entry: it copies the reply into the buffers the call named and completes the call, or completes it as `PeerClosed`, `Timeout` or `Cancelled` and destroys a reply that arrived for a call already ended. A thread of another process waiting on the same port leaves the work at the head. The reply stays at the head of the caller's end from when it is matched until it is collected. A reply the call's buffers cannot hold fails the call with `BufferTooSmall` and is destroyed. The kernel's timer is told when a call brings the earliest deadline forward (`ChannelCallMachine.callDeadlineChanged`) and calls `expireCalls`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §16.4 rule 2 says the reply arrives as a completion and §16.5 that a cancelled call's reply is discarded; neither says which thread copies the reply. The server's write runs in the server's address space under the pair's lock, where the caller's buffers cannot be pinned (pinning may sleep, and the lock order is handle table, pair, port). Parking the ending on the port keeps the write constant-time and lock-ordered, reuses the drain a ring's channel operations already have, and lets the copy run in the one process whose memory it names. Leaving the reply queued until collection needs no second buffer for it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2539, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
