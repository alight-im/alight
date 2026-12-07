import DocKit

/// DocKit conversion of `PW-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-007 — Power.scheduleWake alarms use Boot-time one-shot fixed slots indexed by two intrusive…", path: "tarwin/decisions/pw/pw-007-power-schedulewake-alarms-use-boot-time-one-shot-c83acfa9")
enum DecisionPW007PowerSchedulewakeAlarmsUseBootTimeC83ACFA9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Power.scheduleWake` alarms use Boot-time one-shot fixed slots indexed by two intrusive heaps: deadline order for delivery and window-end order for low-power wake programming. The alarm record carries the already validated completion port and key with its process attribution. The caller tolerance is slack after the deadline, as in Timer.set; a saturated window end never wraps. Once registered, alarms have no process-teardown drop operation because the wake must survive to resume or relaunch the requester, but completion-port cancellation still cancels the backend alarm before committing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §18.2 says the call is equivalent to a wake Timer that survives process death and names a Boot-time deadline ± tolerance, while Tarwin §17.2 defines timer slack as coalescing after a deadline. Treating tolerance as the same post-deadline slack preserves the no-early-fire rule; the second heap is the narrowest fixed-storage index that lets suspend arm the latest safe wake without scanning alarm history.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1101, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
