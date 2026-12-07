import DocKit

/// DocKit conversion of `EX-149` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-149 — A process's standing in the job tree is one read: JobTree.standing(_:) answers a…", path: "tarwin/decisions/ex/ex-149-a-process-s-standing-in-the-job-tree-000cda11")
enum DecisionEX149AProcessSStandingInThe000CDA11 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A process's standing in the job tree is one read: `JobTree.standing(_:)` answers a `ProcessStanding` (run, frozen or to terminate, with the jetsam band, I/O ceiling, CPU share, QoS ceiling and footprint limit of its job as narrowed by every ancestor) in one walk from the process's job to the root, and `KernelTaskSpace.standing(of:)` takes it under the job-tree lock. `Job.setPolicy` kicks every process beneath the job when the policy it stores differs from the one in force, as `Job.kill`, `Job.freeze` and `Job.thaw` already did; a call that restates the policy kicks nobody. `CallMachine.kick` is the one notification for all of them: the work it queues reads the standing outside the tree lock and hands it on (the address space's frozen state and reclaim order, the jetsam band, the scheduler's share and ceiling, the request queues' I/O rank).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 11.1 makes the job the unit of freeze, jetsam band, CPU share and I/O ceiling, and those policies have consumers in other packages (sections 12, 13.10, 20.2) which the call layer must not link. The kick already reached exactly the affected processes with the cost of the subtree; adding a second callback per policy field would multiply machine requirements, whereas one kick plus one read keeps conformers unchanged and gives the consumer a consistent snapshot rather than a field at a time. A policy change did not kick before, so a narrowed share or band could not have reached a running process at all.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 939, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
