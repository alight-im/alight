import DocKit

/// Conceptual guide to aarch64 interrupt, timer and hardware-accounting surfaces.
@DocPage(title: "aarch64 interrupts and time", path: "tarwin/arch-aarch64/interrupts-time")
enum TarwinAarch64InterruptsTimeGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin treats the GICv3 CPU interface and architectural timer as machine contracts, not as device-driver conveniences. Interrupt identity, priority, group, trigger, routing, active state and completion are represented exactly because an incorrect interrupt acknowledgement can terminate the wrong device operation or lose a watchdog event. Likewise, the counter and timer registers are shared evidence used by scheduling, user timekeeping, power management and profiling; each surface names which architectural clock it reads.
        """#)

        DocText("GIC priority model").docHeading(1).tocID("gic-priority-model")

        DocText(#"""
        GIC priority bytes use their implemented high bits. Numerically lower values are higher priority and ICC_PMR masks priorities numerically greater than its value. The implementation width is read from the CPU interface and only canonical bytes are accepted; rounding a noncanonical byte would silently program a different priority on different silicon.
        """#)

        DocText(#"""
        Tarwin's pseudo-NMI plan assigns watchdog evidence a higher priority than profiling, and both a higher priority than ordinary interrupts. Ordinary critical sections therefore mask through ICC_PMR rather than DAIF once the plan is installed. This is not a claim that the architecture has a true unmaskable NMI: it is a precise priority policy that keeps lockup and profiling evidence deliverable inside short ordinary-interrupt exclusion while still allowing full architectural masking at entry boundaries.
        """#)

        DocText("CPU-interface lifecycle").docHeading(1).tocID("cpu-interface-lifecycle")

        DocText(#"""
        Local CPU-interface initialization is fail-closed. The primitive enables system-register access, proves the implemented priority width, selects separate priority-drop and deactivation, clears exactly the active-priority registers that exist for that width, programs the binary point and priority mask, enables Group 1 and proves the readback. A CPU that cannot complete that sequence is unsupported interrupt hardware, not a partially usable controller.
        """#)

        DocText(#"""
        Group-1 completion is split deliberately. Acknowledgement reads IAR, source quiescence and controller masking happen first, EOIR drops the running priority, and DIR performs deactivation only when the interrupt object is complete. Collapsing those operations would make a device interrupt look finished while its handler-owned work could still be in flight.
        """#)

        DocText("Wired interrupts, SGIs and LPIs").docHeading(1).tocID("wired-sgi-lpi")

        DocText(#"""
        Wired interrupt decoding preserves interrupt-parent and trigger evidence from firmware. SPIs, PPIs and private per-CPU interrupts have distinct register geometry even when their numeric interrupt identifiers look adjacent. Group assignment combines IGROUPR and IGRPMODR exactly and reports what the controller read back, because private-peripheral register banking makes a write-only assumption unsafe.
        """#)

        DocText(#"""
        Kernel IPIs are architected SGIs with fixed meanings for reschedule, remote function call and stop. Their priority and target-list encoding are validated before one ICC_SGI1R write exists. Stop behavior is terminal and does not share ordering with an ordinary remote call merely because both travel through the same instruction.
        """#)

        DocText("Private peripheral interrupts").docHeading(1).tocID("private-peripheral-interrupts")

        DocText(#"""
        PPIs are not small SPIs. They are per-CPU redistributor state in a linear private register file: ordinary PPIs occupy the low entries and extended PPIs continue after them, so the architectural INTID is never used directly as a register index. The private-line surface validates redistributor PPInum evidence before any access, treats malformed group or trigger readback as foreign ownership rather than as a writable reset value, and installs a line masked before assigning non-secure Group 1, priority and trigger.
        """#)

        DocText(#"""
        Installation drains pre-ownership pending evidence once, before publication. Completion is deliberately different: it re-enables the line without clearing the controller latch because a new edge may have arrived while the driver-owned source was being serviced. Source quiescence belongs to the timer, PMU or statistical-profiling owner; the redistributor transition proves only controller delivery state. This separation is what lets the performance overflow line carry hard-lockup and profiling counter bits without pretending that one GIC interrupt identifier can distinguish them.
        """#)

        DocText(#"""
        Firmware-described performance interrupts are admitted as exact bindings. The PMU overflow PPI uses the watchdog pseudo-NMI priority because the same architectural line can carry lockup evidence and counter-session overflow; the SPE buffer PPI uses the profiling priority and is accepted only in its level-sensitive form. Firmware polarity is retained as wire evidence, but it is not invented as a GIC trigger bit because ICFGR has no polarity encoding. A fixed bitmap allocation proves that performance, profiling and timer owners do not claim the same scarce PPI before any CPU's redistributor is written.
        """#)

        DocText(#"""
        LPI configuration and pending tables are indexed by architectural interrupt identifier arithmetic. ITS command encodings are width-checked against GITS_TYPER before bytes are formed: device, event, collection and target fields are not clipped into silently different commands. GICv4.1 direct-injection commands are owned at the same layer because the virtual interrupt controller can only consume exact command evidence.
        """#)

        DocText("Architectural time").docHeading(1).tocID("architectural-time")

        DocText(#"""
        Host monotonic time is the physical counter and host deadlines use the EL2 physical timer CNTHP. CNTVCT is exposed only for composition code that has proved the fixed VHE host regime in which the virtual-count view has the required meaning. CNTVOFF_EL2 remains owned machine state and is published only by exact write/readback, never zeroed incidentally as part of another operation.
        """#)

        DocText(#"""
        User counter access is a deliberate grant field in CNTHCTL_EL2. Publishing access preserves unrelated hypervisor controls and proves the complete resulting value. The architecture package does not decide whether user processes may read counters; it makes the grant boundary exact so the time package cannot accidentally expose more than intended.
        """#)

        DocText("Watchdogs, metering and lockup evidence").docHeading(1).tocID("watchdogs-metering")

        DocText(#"""
        The generic watchdog is modeled as control and refresh frames with architecturally exact register offsets and widths. A watchdog operation is MMIO evidence, so width, alignment and kernel-range membership are checked before the scalar access. Refresh and compare programming are separate operations; composing them into a keepalive or escalation policy belongs to the power and panic owners.
        """#)

        DocText(#"""
        PMU-based hard-lockup and instruction-meter surfaces expose counter selection, event typing, overflow state and bounded control sequences. They do not infer causality. A hard-lockup source is evidence that a CPU failed to make progress under a policy chosen elsewhere; instruction-meter evidence is accounting input, not a completed scheduler charge.
        """#)

        DocText("General performance counters").docHeading(1).tocID("performance-counters")

        DocText(#"""
        General PMU sessions are fixed-width architecture evidence rather than an assumed Linux-style perf implementation. PMCEID0 and PMCEID1 expose the architectural common events the part really implements; implementation-defined event numbers are admitted only behind nonzero CPU-model evidence supplied by the composition that owns that table. Counter allocation is a bounded bitmap, never a scan over sessions, and high counters are reserved for watchdog or native-probe owners by policy rather than overwritten by a later allocation.

        PMEVTYPER privilege filtering is explicit. User sessions exclude EL1 and admit host EL0; kernel sessions exclude EL1 and EL0 while setting NSH for Tarwin's non-secure EL2 kernel; system sessions combine those host scopes without silently charging guest time. Counting sessions widen wrapping 32-bit evidence in software. Sampling sessions load the negated period, enable the exact counter interrupt bit and require overflow bit, counter enable, interrupt enable and event-type ownership before consuming a shared PMU interrupt. A restart verifies the reload and enable evidence, and a failed read never invents continuity for the missing interval.
        """#)

        DocText("Call-chain capture").docHeading(1).tocID("call-chain-capture")

        DocText(#"""
        Sampling evidence includes a bounded AArch64 frame-pointer chain. Element zero is the interrupted program counter; later entries are link values in caller order. The walker validates the ABI shape before trusting it: frame records are sixteen-byte aligned and wholly inside the sampled stack window, caller frame pointers move upward because the stack grows down, a zero initial frame pointer is the complete ABI root, and a zero link value or non-monotonic pointer is corruption evidence rather than another frame. Memory itself is supplied through a safe composition primitive, so capture in interrupt context never faults and never follows a stale or attacker-controlled frame pointer outside the sampled stack.

        Capture is fixed-depth evidence, not a best-effort infinite walk. A depth limit preserves every proven frame and says so explicitly; unreadable, invalid or cyclic chains retain partial caller evidence with a distinct termination reason. This is the architectural input that a PerformanceSession serializes beside its counter identity and sample ordinal. Guarded-control-stack corroboration remains a separate machine-dependent composition boundary because ordinary loads do not have a universal non-invasive contract for GCS memory.
        """#)

        DocText("Statistical profiling").docHeading(1).tocID("statistical-profiling")

        DocText(#"""
        Arm SPE is the statistical-profiling extension used when the machine proves it. Discovery is exact hardware evidence: ID_AA64DFR0_EL1.PMSVer admits only the architectural versions whose contract the port implements, PMBIDR.P refuses a buffer owned by a higher exception level, alignment and maximum-record encodings are bounded, unknown counter or interval encodings fail closed, and PMSEVFR support is measured only after profiling and the buffer are quiesced. The implementation never assumes that an unknown future encoding is merely a larger version of the one it knows.
        """#)

        DocText(#"""
        Tarwin's host execution regime makes PMSCR_EL2 the control boundary. E2SPE profiles the non-secure EL2 kernel and E0HSPE profiles host EL0 user work; PMSCR_EL1 is guest-control evidence, not a synonym for Tarwin's kernel and user boundary. Session scope is therefore explicit as user, kernel or system. Guest attribution and the entitlement decision that permits kernel, physical-address or machine-wide collection remain composition responsibilities rather than hidden architecture defaults.
        """#)

        DocText(#"""
        A sample interval is represented in operations and encoded once into PMSIRR's architectural field. Type, event, inverse-event, inverse-data-source and latency filters are admitted only when PMSIDR says they exist, and event bits are checked against the measured implementation mask. Random interval perturbation requires exact-random evidence and discard-on-full requires SPEv1p2. Unsupported configuration is refused before a register write exists; no profile is silently degraded into a different measurement.
        """#)

        DocText(#"""
        Profiling buffers are pinned contiguous virtual memory with a base aligned to the implementation's write alignment and an end exactly representable in PMBLIMITR. The architecture surface programs the buffer before enabling record generation, verifies every ownership-significant readback, stops generation before draining, and treats impossible pointer evidence as corruption rather than as a byte count. Interrupt service decodes PMBSR without clearing it: loss, collision, buffer-full, translation-fault and malformed event evidence remain intact until the performance-session owner has consumed the bytes. Rearming makes the pointer and limit sane first, clears the syndrome second and only then re-enables profiling. This ordering is the difference between exact sampling evidence and records written over memory their consumer has not finished reading.
        """#)

        DocText("Scale discipline").docHeading(1).tocID("scale-discipline")

        DocText(#"""
        Controller operations are indexed and fixed-size. Redistributor and distributor register selection is arithmetic over the interrupt identity; ITS command construction is bounded by the command's fixed qwords; invalidation and IPI publication do not scan unrelated interrupts. Where a table grows with the implemented interrupt identifier width, allocation shape is validated once and per-operation cost remains constant.
        """#)
    }
}
