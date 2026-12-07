import DocKit

/// DocKit conversion of `EX-197` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-197 — Job freeze does not cancel or restart a blocking system call: the thread remains parked…", path: "tarwin/decisions/ex/ex-197-job-freeze-does-not-cancel-or-restart-a-825f377e")
enum DecisionEX197JobFreezeDoesNotCancelOr825F377E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Job freeze does not cancel or restart a blocking system call: the thread remains parked in the kernel operation, and the freeze gate is applied only when that operation produces its real result and the thread next returns to user. Thread or process termination terminates the park without a user-visible result; explicit cancellation produces exactly `Cancelled` and a deadline exactly `Timeout` in the Kernel subsystem with zero detail.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 11.1 says freeze stops threads at the next return to user, not that it rewinds kernel operations. Inventing restart or cancellation would make an asynchronous completion possibly observe a call its owner never completed; termination cannot return a result because the thread never resumes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2956, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
