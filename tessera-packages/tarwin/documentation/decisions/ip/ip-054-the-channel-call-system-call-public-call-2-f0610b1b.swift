import DocKit

/// DocKit conversion of `IP-054` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-054 — The Channel.call system call (public call 2, twelve register words) is…", path: "tarwin/decisions/ip/ip-054-the-channel-call-system-call-public-call-2-f0610b1b")
enum DecisionIP054TheChannelCallSystemCallPublicF0610B1B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `Channel.call` system call (public call 2, twelve register words) is `AsyncChannelCalls` in `tarwin-ipc/Sources/TarwinIPCObservers/AsyncChannelCalls.swift`. It submits through `RingChannelCallExecutor`, the same code a ring `Channel.call` record runs, with the eight message operands taken from registers in place of the parameter block. The channel handle (Write) and then the port handle (Write) are judged before any user address. The call returns an error, and owes no completion, for a bad handle, a missing right, a malformed operand, a request whose header is not a call request, a transaction already outstanding on that end, and for no room to take the call on: a full endpoint call table or no free completion slot on the port is `ShouldWait`. Once the call is taken on, every outcome is its one completion (kind Service): a reply, a request the channel could not accept, `PeerClosed`, and `Timeout`, including a deadline that had already passed at submission, which sends nothing and completes at once.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera section 2.4 says an asynchronous call returns the submission's result only, for validation errors and missing rights, and then delivers exactly one completion; section 10.2 lists `Timeout` among the completion errors of `Channel.call`. Neither says what a submission the kernel has no room for returns, nor where an already-expired deadline is reported. A ring answers a full table by leaving the record in the ring; a system call has nowhere to leave it, and `ShouldWait` is what every other bounded queue here returns, with nothing owed. Reporting an expired deadline as a completion keeps one place where a caller learns of a timeout, whether the deadline passed just before or just after submission. One submission path for both entries means the two cannot drift apart.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1784, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
