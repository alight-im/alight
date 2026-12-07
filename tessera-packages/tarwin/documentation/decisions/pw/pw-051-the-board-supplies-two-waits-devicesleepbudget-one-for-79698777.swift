import DocKit

/// DocKit conversion of `PW-051` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-051 — The board supplies two waits (DeviceSleepBudget): one for all devices' suspension…", path: "tarwin/decisions/pw/pw-051-the-board-supplies-two-waits-devicesleepbudget-one-for-79698777")
enum DecisionPW051TheBoardSuppliesTwoWaitsDevicesleepbudget79698777 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The board supplies two waits (`DeviceSleepBudget`): one for all devices' suspension together, one for each wait on a device's resume. A suspend not answered inside the first is reported to the manager's supervisor (`unanswered`), withdrawn with a resume request, and fails the transition, which rolls the already-suspended devices back. If the withdrawal is not answered or is refused the device is `lost`: it is not asked again until the manager reinstates it. A resume not answered in time is waited for again on the same request when recovery retries; a refused one is asked afresh.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A driver that never answers must not hang a sleep or a shutdown (§26.1 has no state for it), and DeviceKit.md section 8 already makes a hung driver its supervisor's concern. The spec gives no timeout; DeviceKit.md section 16.3's 300 ms is a requirement on reference devices, so the bound is the board's, not a constant here.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1835, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
