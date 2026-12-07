import DocKit

/// DocKit conversion of `TS-147` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-147 — BootstrapCPU.replyAndWait (forwarded by SchedulerHeart and KernelDirectCPU) is reply…", path: "tarwin/decisions/ts/ts-147-bootstrapcpu-replyandwait-forwarded-by-schedulerheart-and-8d1b6e5d")
enum DecisionTS147BootstrapcpuReplyandwaitForwardedBySchedulerheartAnd8D1B6E5D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `BootstrapCPU.replyAndWait` (forwarded by `SchedulerHeart` and `KernelDirectCPU`) is `reply` with the server thread left parked as a receiver of the loan's service under a new token, answering `BootstrapCPU.ReplyWait` (`failed`, `replied`, `parked(Receiver)`). The server's slot goes from serving to receiving with no pass through the ready state; the token it was called under stays spent. When no further token can be made the operation is `reply` and answers `replied`. In `TarwinSchedKernel` the server thread's `direct` returns when a call runs it again or its wait is withdrawn, as after `waitForService`. The result type is the scheduler's own; a composing kernel maps it to the IPC boundary's `DirectSwitchReplyWait` in its conformance.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The IPC boundary's `DirectSwitchCPU.replyAndWait` (IP-082) lets a server reply and wait for its next request in one system call; a scheduler without it makes the server runnable, so it is selected, runs only to park again, and a call arriving before that finds no receiver and takes the queued path instead of the direct switch (sections 12.5 and 16.4). Parking in the reply costs no selection and no extra thread switch. `TarwinSched` does not import the IPC package, hence its own result type.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2484, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
