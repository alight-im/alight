import DocKit

/// DocKit conversion of `OB-077` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-077 — Sessions come from a fixed pool of pinned records the composition provides…", path: "tarwin/decisions/ob/ob-077-sessions-come-from-a-fixed-pool-of-pinned-a0055317")
enum DecisionOB077SessionsComeFromAFixedPoolA0055317 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Sessions come from a fixed pool of pinned records the composition provides (`KernelCounterSpace`); an object is found from its header address by arithmetic. The `CallMachine.destroy` hook only queues a destroyed session; `settle`, run with no lock held at the start of every performance-session call, after a handle close and from the timer tick while work is pending, stops it and frees its counters (OB-031), and `reclaim` returns the slot to the pool after the object space's read epoch. The machine supplies two hooks (`CounterCallMachine`): `withCpuCounters`, the calling CPU's `CpuCounters` with interrupts masked, and `reapCountersElsewhere`, the remote call that makes every other online CPU run `CpuCounters.reap`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        `destroy` runs under whatever locks the releasing path holds, where a remote call to other CPUs cannot be made; deferring is the pattern the other kernel object spaces use. A fixed pool keeps creation free of allocation (section 8.1) and bounds what a process can make the kernel hold.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 467, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
