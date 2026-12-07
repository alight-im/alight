import DocKit

/// DocKit conversion of `PW-085` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-085 — A due wake posts its completion with the first result word 1 and the second the…", path: "tarwin/decisions/pw/pw-085-a-due-wake-posts-its-completion-with-the-7a6502bb")
enum DecisionPW085ADueWakePostsItsCompletion7A6502BB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A due wake posts its completion with the first result word 1 and the second the Boot-clock instant of delivery, releases the port and calls `resumeForWake`; when the port is closed the process is still resumed. `PowerCallMachine.powerDeadlineChanged` is called under the power lock whenever the earlier of the next lock expiry and the next wake deadline changes, and the kernel's timer for it calls `service`, which expires locks and delivers at most a given number of wakes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        "The completion is the wake itself" (LibTessera §18.2) gives no payload; the instant lets a client see how far inside its tolerance it was woken. The resume is the purpose of the call and does not depend on the port. One deadline is all the wake-capable timer needs, and a bounded batch keeps the time under the lock bounded.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1869, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
