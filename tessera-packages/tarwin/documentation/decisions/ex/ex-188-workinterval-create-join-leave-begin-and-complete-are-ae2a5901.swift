import DocKit

/// DocKit conversion of `EX-188` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-188 — WorkInterval.create, join, leave, begin and complete are train-private calls in a new…", path: "tarwin/decisions/ex/ex-188-workinterval-create-join-leave-begin-and-complete-are-ae2a5901")
enum DecisionEX188WorkintervalCreateJoinLeaveBeginAndAE2A5901 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `WorkInterval.create`, `join`, `leave`, `begin` and `complete` are train-private calls in a new bank at `0x10800`; lexical order inside the bank fixes their generated numbers without renumbering any existing call. `create` takes no word and answers the handle, `join` and `leave` take (interval, thread), `begin` takes (interval, start, deadline) and answers the epoch, and `complete` takes (interval, epoch). The kernel keeps the objects in the fixed pinned pool of `tarwin-syscall/work-intervals`; membership is found from a thread koid in an open-addressed index, and the scheduler charges one running slice to the interval in progress without scanning other intervals.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.4 defines the group and its scheduling use but LibTessera has no public call index for it, and section 10.2 makes the private interface train-specific. The kernel must not allocate in a system call or let a call cost more as the number of intervals or threads grows.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 978, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
