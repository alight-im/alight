import DocKit

/// DocKit conversion of `PW-045` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-045 — From the admission of a sleep, or the start of a shutdown, until that transition has…", path: "tarwin/decisions/pw/pw-045-from-the-admission-of-a-sleep-or-the-f2d79c4d")
enum DecisionPW045FromTheAdmissionOfASleepF2D79C4D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        From the admission of a sleep, or the start of a shutdown, until that transition has finished (including a recovery that is still retrying), the policy answers no to every polling question, and the composition revokes the directory's grants with `suspendRingPolling` before it suspends devices and grants them again with `resumeRingPolling` after. Allowances themselves survive a sleep. After a shutdown the platform accepted, the policy stays in `off` and admits nothing further.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A CPU that polls rings continuously never reaches the idle state §26.1 parks it in, and its polled rings hold no doorbell notification that could be delivered late; the spec orders neither. Taking the grants back first lets each polled port return to notification mode through the IPC layer's own retirement path (IP-053) rather than being stopped mid-turn.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1829, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
