import DocKit

/// DocKit conversion of `EX-205` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-205 — A restartable blocking syscall uses a two-step publication edge: if its condition is…", path: "tarwin/decisions/ex/ex-205-a-restartable-blocking-syscall-uses-a-two-step-ba8d8b34")
enum DecisionEX205ARestartableBlockingSyscallUsesABA8D8B34 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A restartable blocking syscall uses a two-step publication edge: if its condition is already true no waiter is published; after a waiter is published the condition and the exactly-once park token are rechecked before sleeping. An already terminal token wins over a simultaneously true condition, and the waiting thread that itself observes the condition must claim completion and unlink its waiter rather than sleeping.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The object/queue contracts require no lost wake and exactly-once completion but do not name the internal ordering. Publication followed by serialized recheck closes the interval in which completion otherwise could have happened before the waiter became visible, while giving the terminal token precedence preserves EX-198's single winner. The decision is fixed-cost (`restartableEventDecision` benchmark), independent of waiter count.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3018, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
