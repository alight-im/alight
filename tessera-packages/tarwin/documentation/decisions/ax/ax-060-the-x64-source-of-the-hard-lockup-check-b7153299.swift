import DocKit

/// DocKit conversion of `AX-060` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-060 — The x64 source of the hard-lockup check of section 30.2 rule 2 is a performance counter…", path: "tarwin/decisions/ax/ax-060-the-x64-source-of-the-hard-lockup-check-b7153299")
enum DecisionAX060TheX64SourceOfTheHardB7153299 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 source of the hard-lockup check of section 30.2 rule 2 is a performance counter whose overflow the local APIC delivers as an NMI (`tarwin-arch-x64/Sources/TarwinArchX64/HardLockupSource.swift`: `X64LockupCounter`, `X64HardLockupSource`). (1) The counter is chosen from CPUID: on Intel, with architectural performance monitoring version 2 or later, fixed counter 2 (reference cycles, at the TSC's rate) where the CPU counts that event, else fixed counter 1 (core cycles); on AMD, counter 0 with event 0x76 (CPU clocks not halted), under a hypervisor only where CPUID names core counters or PerfMonV2. A CPU with neither has no source. The counter counts in user and kernel mode and only while the CPU is not halted. (2) `arm` stops the counter, clears its overflow, loads the negated period, sets the local-APIC performance entry to NMI unmasked and then enables the counter (and its global enable bit where there is one), reading every register back; where a write did not take, the counter is left stopped, the performance entry is put back as it was and the answer is false. Other counters' control, enable and status bits are never changed. (3) In the NMI handler `claim` answers whether the NMI may be the counter's: its control is as armed and its overflow is recorded (Intel: its bit of `IA32_PERF_GLOBAL_STATUS`; AMD: the counter's top implemented bit is clear). It then reloads the period, acknowledges the overflow and rewrites the performance entry; otherwise it writes nothing. The NMI handler asks for a stop request (AX-043) and for the counter on every NMI, since one NMI can stand for both, and runs `LockupDetector.checkHard` when the counter is claimed. (4) The period is in counts; `init(counter:nanoseconds:countsPerSecond:)` converts in 64-bit arithmetic and refuses a period of zero counts or one the counter's width cannot hold with its top bit set. (5) The counter belongs to the watchdog: the performance-counter composition of section 28.3 does not give it to a profiler, and while a source is armed every performance-counter interrupt of that CPU is an NMI. (6) rv64 has no counterpart: the supervisor ISA has no non-maskable interrupt and a counter-overflow interrupt is held back by sstatus.SIE, so an rv64 hart's interrupt heartbeat is checked by its neighbour's timer (`LockupDetector.checkNeighbour`), and the stop that follows reaches a hart that holds ordinary interrupts back with the interrupt-file threshold (AR-046).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 30.2 says the hard-lockup detector uses NMIs or pseudo-NMIs and names no source. On x64 the only NMI a CPU can raise for itself periodically is a counter overflow; a neighbour's NMI can stop a CPU but cannot make it check itself on time when every neighbour is stuck too. Unhalted cycles keep an idle CPU asleep, which the lockup detector does not monitor anyway. Reference cycles are preferred because the period is then exact at any frequency; with core cycles the composition has to choose a period for the highest frequency and accept a longer one at lower frequencies. A fixed counter needs no event encoding and no full-width-write capability, and leaves the general counters to profiling. The read-back exists because hypervisors without a virtual PMU accept and drop writes to AMD's base counters; opening the performance entry for a counter that does not count would only add a source of unexplained NMIs. Host tests model Intel, AMD and PerfMonV2 counters and a processor that drops writes; no emulator available to the package's probes implements performance counters (QEMU's own emulation has none, and the development host's KVM exposes none), so there is no live probe yet.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2685, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
