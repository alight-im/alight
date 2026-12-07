import DocKit

/// DocKit conversion of `IP-065` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-065 — The direct path takes the other process's handle table as an optional pointer (peer:)…", path: "tarwin/decisions/ip/ip-065-the-direct-path-takes-the-other-process-s-9b93d82e")
enum DecisionIP065TheDirectPathTakesTheOther9B93D82E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The direct path takes the other process's handle table as an optional pointer (`peer:`), nil when its lock is not held. With nil, a message without handles is still delivered directly into the message area of a receiver in another process; a message with handles is delivered directly only when the receiver's area has transit storage (IP-080); without it a request is queued on the channel and the parked receiver woken, and a reply is written to the caller's channel end, where the caller installs the handles itself under its own table lock when it collects. A receiver in the sender's own process is never switched to directly. The forms taking `receiver: inout HandleTable` remain and pass the table through.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A direct delivery touches the receiver's table only to install handles. Process table locks are one lock class and the lock-order validator refuses a class taken twice, so a system call can hold only its own process's table; RIDL calls of §16.4 rule 5 mostly carry no handles, so the fast path stays direct for them and the rest uses the channel path §16.4 rule 3 already names.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1795, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
