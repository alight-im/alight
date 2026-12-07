import DocKit

/// DocKit conversion of `TS-120` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-120 — The x64 run of the multiprocessor scheduling probe…", path: "tarwin/decisions/ts/ts-120-the-x64-run-of-the-multiprocessor-scheduling-probe-d0eb077f")
enum DecisionTS120TheX64RunOfTheMultiprocessorD0EB077F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 run of the multiprocessor scheduling probe (`tarwin-sched/tests/X64SMPSchedulingProbe`) starts CPUs 1 to 3 with the architecture package's INIT and startup commands (`X64StartupIPIs`) through a real-mode trampoline of its own, gives each CPU its control block, descriptor tables, x2APIC and TSC-deadline timer, and sends the kernel's own reschedule interrupt (`x64SendKernelIPI`). Monotonic there is the raw time-stamp counter: unlike the one-CPU run (TS-115) the clock does not leave out the time the hypervisor took. Each CPU instead enables KVM's stolen-time record, the probe prints the four records' sum when it ends (`host.stolen.ns`), and `run.sh` reads a failed run against it: a failure after less than one millisecond of stolen time, the tightest bound the scenario checks, is a failure at once; a failure after more is run again, at most ten runs in all, and when every run was disturbed the script reports the probe as not executed (exit 77). A run passes only by holding every bound in the host's time. The idle wait is `sti; hlt` in the probe's own assembly.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        One clock serves four CPUs, and a clock that subtracts each CPU's own stolen time differs between them and steps backward for a thread that migrates, which the scheduler rightly refuses (`nonMonotonicClock`); the records are also written only when a CPU comes back, so no sum or maximum of them gives a clock that is both monotonic and exact. Leaving the clock raw keeps every figure the probe prints true, and moves the question of whether the host disturbed a run to where it can be answered, after the run. Stolen time below the tightest bound cannot account for any failed check, so such a failure is the scheduler's; above it the run measures the host. Reporting persistent disturbance as not executed rather than as failed keeps the result truthful on a shared build machine: with a load of 25 on 8 processors about one run in 25 passed, each of them after the host had taken 0.8 to 1 s of the four CPUs' roughly 14 s. The architecture package's trampoline turns on supervisor shadow stacks, which the available processors lack, and its wait is a bare HLT, which with interrupts masked never ends; an idle loop that unmasks first would lose an interrupt arriving in between, so the pair must be the two adjacent instructions. Both belong to the architecture package to offer and are not the scheduler's to change. The interrupts-masked windows the run reports are in host time on a hypervisor and are not a §12.9 measurement.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2445, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
