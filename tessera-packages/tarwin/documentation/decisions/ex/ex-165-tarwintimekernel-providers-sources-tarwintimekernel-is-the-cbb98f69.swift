import DocKit

/// DocKit conversion of `EX-165` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-165 — TarwinTimeKernel (providers/Sources/TarwinTimeKernel) is the kernel's clocks joined to…", path: "tarwin/decisions/ex/ex-165-tarwintimekernel-providers-sources-tarwintimekernel-is-the-cbb98f69")
enum DecisionEX165TarwintimekernelProvidersSourcesTarwintimekernelIsTheCBB98F69 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TarwinTimeKernel` (`providers/Sources/TarwinTimeKernel`) is the kernel's clocks joined to the call context: `KernelClockSpace` owns the one `PublishedClocks` and its time page, and `KernelTimeContext` conforms to `TimeCallClock`, `TimeDetailsSource` and `ClockControlContext`. `Time.read` of `Monotonic`, `Boottime` and `Realtime` reads the time page as a process does, without a lock, and takes the clock lock only when an update is being published; `Realtime` is refused with status 23 while UTC is unset, and all three while the system suspends. `ProcessCpu` is `TaskUsageMachine.usage(ofProcess:).cpuTime` of the caller and `ThreadCpu` is `TimeCallMachine.cpuTimeOfCurrentThread()`. `Time.resolution` answers the counter's period in nanoseconds, rounded up, for all five clocks. `Time.realtimeDetails` answers `monotonicOffset` as UTC minus Monotonic at the call, `synchronised` and `errorBound` as the last step or slew gave them (false and 0 for a boot-time real-time-clock reading), and `lastSet` as the Monotonic instant of the last step or slew (0 for the boot-time reading); a leap changes none of them. Suspend and resume go through `KernelClockSpace.update` under the `Power` resource's koid. The machine's `clocksChanged` runs under the clock lock after the page shows the change. The clock lock is class 27, a leaf of the call kernel's order, taken inside `critical`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 10.4 makes the page the fast path and the call the same answer, so the kernel reads the page it publishes. Section 17.1 lists the five clocks and LibTessera section 12 the record. Timers on UTC deadlines must be replanned before a second change, which is why the callback is under the lock.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 955, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
