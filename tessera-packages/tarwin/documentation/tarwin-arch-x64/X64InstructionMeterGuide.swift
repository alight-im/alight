import DocKit

/// Conceptual documentation for the x64 retired-instruction meter used by
/// native-probe enforcement.
@DocPage(title: "x64 retired-instruction meter", path: "tarwin/arch-x64/instruction-meter")
enum X64InstructionMeterGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin's verified native probes have a worst-case instruction bound, and section 27.2 requires that bound to be enforced by the machine at run time. On x64 the meter is one architectural performance counter of the CPU executing the hook. It counts retired instructions in ring 0 only, free-runs without an overflow interrupt and is never lent to a statistical profiling session. The meter is claimed once for the life of the kernel composition; losing it means the composition must not attach probes, not that hits are allowed to run unmeasured.
        """#)

        DocText("Counter selection").docHeading(1).tocID("counter-selection")

        DocText(#"""
        Intel CPUs publish architectural performance monitoring through CPUID leaf 0x0a. Fixed counter 0 is preferred when present because it is architecturally the instructions-retired counter and consumes no programmable counter. If boot composition has reserved that fixed counter, or the CPU does not implement it, the meter uses the highest unreserved programmable counter whose CPUID evidence proves the instructions-retired event. Reserving high counters first leaves the low registers available to profiling implementations that scan in their own architectural order.
        """#)

        DocText(#"""
        AMD CPUs use the core performance counters. The legacy form has four counters at the original MSR window; the extended form has six counters at the extended window. Under a hypervisor those counters are trusted only when CPUID explicitly names the core-counter or PerfMonV2 evidence, because an otherwise architectural MSR may not exist in the virtual machine. PerfMonV2's global registers are used for ownership evidence where CPUID reports them, but they are not required for the legacy form.
        """#)

        DocText(#"""
        Discovery inputs are register images, not policy booleans. Embedded target code can collect those images from the executing CPU with the architecture package's CPUID evidence primitive; boot composition still owns when CPU admission is serialized and which CPU the meter is armed on. Missing leaves are zero, event-vector bits mean exactly what the architecture says they mean, and a counter outside the valid width range is no meter. This keeps a malformed hypervisor or firmware CPUID description fail-closed instead of letting it manufacture measurement evidence.
        """#)

        DocText("Exact programming").docHeading(1).tocID("exact-programming")

        DocText(#"""
        The programmable-counter control is the architectural instructions-retired event with OS set and USR, interrupt-enable and every sampling modifier clear. Kernel interrupt handlers that interrupt a probe hit are included in the measurement because they are ring-0 work the hit caused the CPU to service. User work is excluded because no user instruction executes inside a hook hit and user retirement must not consume a kernel probe's verified budget.
        """#)

        DocText(#"""
        Intel fixed counter 0 needs no event-select register; its four-bit fixed-control field is programmed to count ring 0 on this logical processor with user counting, any-thread collapse and overflow interrupt clear. Programmable Intel counters are enabled through IA32_PERF_GLOBAL_CTRL after the event-select image reads back exactly. AMD counters use the legacy or extended PerfEvtSel address selected by CPUID and, where PerfMonV2 exists, the matching global enable bit.
        """#)

        DocText(#"""
        Arming is ordered as disable, zero, verify the stopped zero, program exact controls, enable and read back ownership evidence. If any write does not take, the counter and its interrupt are left disabled and the arm answers false. The architecture surface does not retry endlessly or accept a nearby control image: measurement evidence that cannot be proved is absent.
        """#)

        DocText("Widening and hit comparison").docHeading(1).tocID("widening")

        DocText(#"""
        Hardware counters are narrower than 64 bits on real machines. The architecture meter keeps the last raw reading and widens one wrapping forward distance at a time into a CPU-local 64-bit total. The comparison that matters is always the before/after pair of one hit. A hit's verified bound is far inside half the width of even a 32-bit counter, so modular subtraction is exact there even if the absolute total has crossed many wraps over the life of the boot.
        """#)

        DocCode(#"""
        before = readInstructionMeter()
        runVerifiedProbeHit()
        after = readInstructionMeter()
        cost = after - before
        """#, language: "text")

        DocText(#"""
        A read first revalidates the exact ownership image: counter enabled, overflow interrupt still absent, global enable present where the register form has one and event programming unchanged. If that evidence is broken, the read returns no measurement and does not advance the widened total. A zero difference is therefore meaningful only when the machine remained owned by the meter for the whole hit.
        """#)

        DocText("Composition responsibilities").docHeading(1).tocID("composition")

        DocText(#"""
        The architecture package does not decide hook admission, probe budgets, counter-session scheduling or which counter the hard-lockup source reserves. Boot composition owns those decisions. It must reserve the watchdog counter before meter discovery, arm one meter on every CPU that can execute probe hooks, keep meter use CPU-local and revalidate or restore the counter across power transitions that lose performance-monitoring state.
        """#)

        DocText(#"""
        The trace package's generic counter scheduler must treat the meter slot as permanently busy. This is not merely an optimization: if a session reprograms the counter during a hit, the hit's after reading is no longer a measurement of the hit. The slot namespace is therefore explicit: programmable counters occupy slots 0 through 31 and Intel fixed counters occupy slots 32 upward.
        """#)

        DocText("Validation meaning").docHeading(1).tocID("validation")

        DocText(#"""
        Host tests model Intel fixed and programmable forms plus AMD legacy, extended and PerfMonV2 forms. They prove kernel-only counting, exact wrap widening, reservation-aware discovery, write-failure cleanup and refusal to advance after ownership corruption. Scale coverage repeatedly performs discovery and widening so these operations remain constant-work in the fields they inspect rather than growing with counter or boot history.
        """#)

        DocText(#"""
        Those tests are necessary but not sufficient machine evidence. `tests/InstructionMeterProbe` boots the production discovery, counter-selection, MSR-programming, arming and widening path as a bare-metal x64 kernel under QEMU/KVM or TCG and requires independent intervals of ring-zero work to advance the widened meter while ownership readbacks remain exact. A host or virtual CPU that enumerates no provable counter, drops the programming or never advances it reports explicit missing equipment evidence (`NOT RUN`), never a pass. Physical-reference acceptance remains separate.
        """#)
    }
}
