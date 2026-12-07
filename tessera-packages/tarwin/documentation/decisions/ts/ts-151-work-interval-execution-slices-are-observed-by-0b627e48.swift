import DocKit

/// DocKit conversion of `TS-151` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-151 — Work-interval execution slices are observed by WorkIntervalAccountingMachine…", path: "tarwin/decisions/ts/ts-151-work-interval-execution-slices-are-observed-by-0b627e48")
enum DecisionTS151WorkIntervalExecutionSlicesAreObserved0B627E48 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Work-interval execution slices are observed by `WorkIntervalAccountingMachine` (`tarwin-sched/Sources/TarwinSched/WorkIntervalAccountingMachine.swift`), a SchedulerMachine adapter paired exactly at the accounting hooks: a slice opens after the incoming frame restore, closes before the outgoing frame save, and idle opens none. The slice worker is the executing thread, not the scheduling-context charging subject; a mismatched pair, nested open or counter regression latches accounting failed instead of dropping or double-charging work. The adapter hands the raw per-CPU invariant-counter endpoints, CPU index and that CPU's topology capacity to a `SchedulerWorkIntervalSink`; conversion to Monotonic time, epoch splitting, charging the object and raising the boost it reports remain the composition boundary under the scheduler lock. The capacity is not the frequency governor's per-operating-point normalized ppb: WorkInterval reference capacity is declared in CpuOffer capacity units, so a slice uses the static capacity of the CPU it executed on and migration across heterogeneous CPUs is what varies it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.4 makes registered worker execution train the interval, while section 12.5 separately says donated server execution is charged to the caller for CPU accounting. Using the executing thread keeps driver and render workers training the interval whose work they physically perform without reversing donation's CPU-clock owner. The object layer owns epoch state and boost propagation and the clock owner owns counter conversion, so the scheduler machine boundary supplies only exact, nonfabricated slice evidence; a mismatch is fatal to accounting because neither dropping nor inventing part of a slice can produce a truthful estimate.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2488, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
