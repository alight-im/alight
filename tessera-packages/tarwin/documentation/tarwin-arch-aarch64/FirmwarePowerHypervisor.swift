import DocKit

/// Conceptual guide to aarch64 firmware, power transitions, RAS and guests.
@DocPage(title: "aarch64 firmware, power and hypervisor boundary", path: "tarwin/arch-aarch64/firmware-power-hypervisor")
enum TarwinAarch64FirmwarePowerHypervisorGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Firmware is part of the aarch64 machine contract, but it is never trusted beyond the exact operation it performs. PSCI, SMCCC, device-tree and ACPI evidence are decoded as bounded architectural inputs. Return words are checked against the operation's contract, reserved values remain malformed, and a firmware refusal is terminal evidence for that operation rather than a hint to try a different meaning. This discipline keeps boot, idle, reset and virtual-machine control independent of implementation-specific folklore.
        """#)

        DocText("Processor start").docHeading(1).tocID("processor-start")

        DocText(#"""
        Secondary processor publication binds validated firmware evidence to one CPU_ON transaction. Affinity arguments are formed from MPIDR affinity fields only, never the whole MPIDR value with its non-affinity bits. The architecture entry passes raw MPIDR evidence separately so platform topology can still distinguish the hardware identity from the firmware calling convention.
        """#)

        DocText(#"""
        The CPU_ON handoff block has exact physical layout: a stack top, entry address, machine-wide pointer-authentication key block and synchronization ownership. Every field is validated before the firmware doorbell because once CPU_ON is issued the firmware transaction cannot be made un-happen. Exactly-once consumption is composition evidence: a refused or malformed firmware answer does not make an already consumed doorbell safe to repeat.
        """#)

        DocText("Idle and suspend").docHeading(1).tocID("idle-suspend")

        DocText(#"""
        Firmware idle states are entered through PSCI CPU_SUSPEND. A retentive state can return directly; a non-retentive state restarts at a physical entry with the MMU off, so the suspend block carries the transition root, per-CPU state, system-register banks and enough execution state to return as the same logical CPU. Feature-dependent register banks such as memory tagging, guarded control stacks and pointer authentication are named explicitly rather than saved by speculation.
        """#)

        DocText(#"""
        The architectural WFI remains the fallback wake wait when no firmware idle state is admitted. It is a wake boundary, not a complete power state: whoever idles the CPU must have already decided no runnable work exists and must re-check its own conditions after the wait because a wake can be spurious or caused by an interrupt that remains masked.
        """#)

        DocText("Frequency evidence").docHeading(1).tocID("frequency-evidence")

        DocText(#"""
        aarch64 has no model-specific frequency-control register: frequency requests are firmware or platform composition, never an architectural MSR write. What the architecture does supply is exact frequency evidence. FEAT_AMUv1 activity monitors count processor cycles against constant-frequency cycles in the architected counter group, so the ratio of their deltas over one sampling window is the delivered fraction of the reference frequency — the same evidence x64 draws from APERF and MPERF. The package decodes AMCGCR_EL0 counter-group state exactly (a machine with fewer than the four architected group-zero counters, or any reserved nonzero bit, is fail-closed evidence), samples the four counters CPU-locally, and widens the ratio arithmetic exactly: windows whose product cannot be represented are refused rather than clipped into a falsely low delivery ratio, and windows with no reference cycles are no evidence rather than zero frequency. Instructions-retired and memory-stall rates over the same window are the work-intensity evidence the scheduler's utilization decay compares against, so a stalled processor is never mistaken for a fast one. Whether the counters keep running in a firmware idle state is platform evidence the power composition must establish before treating a flat counter as idleness rather than as a stopped clock.
        """#)

        DocText("Reset and firmware interrupt evidence").docHeading(1).tocID("reset-firmware-interrupts")

        DocText(#"""
        System reset and power-off use the exact PSCI or firmware mechanism admitted by machine evidence. Unsupported or malformed firmware behavior is exposed as such; the architecture layer does not convert it into a simulated successful shutdown. Reset is a terminal machine operation, so validation and rollback are not meaningful in the same way as an ordinary device command.
        """#)

        DocText(#"""
        Firmware interrupt descriptions are read once into an architecture-owned machine description. Device-tree interrupt-parent properties and ACPI tables are decoded fail-closed, including trigger type, polarity, interrupt identifiers, controller register ranges and CPU-interface topology. Later driver and power composition consumes this validated evidence instead of reparsing firmware bytes and drifting from the machine inventory.
        """#)

        DocText("RAS and machine check").docHeading(1).tocID("ras-machine-check")

        DocText(#"""
        Reliability, availability and serviceability records are architectural evidence about memory and system errors. Error-record selection, status decoding, address validity, correctedness and syndrome interpretation preserve implementation-defined bits as unknown evidence rather than forcing them into a small legacy enumeration. Scanning is bounded in ERRIDR.NUM order. Feature, status and address are read as one stable record generation, the composition observes and applies every valid record before acknowledgement, and the acknowledgement is an exact compare-and-clear of the status that was read. A record that cannot be selected, keeps changing, or does not become invalid makes the scan incomplete rather than falsely complete.
        """#)

        DocText(#"""
        A machine-check event joins exception evidence with memory-error action classification. It may decide that an uncorrected error is survivable only after a complete scan has produced user-only containment evidence; a partial scan is fatal even when one contained record was already observed, because another unread record may still name kernel or unknown memory. Ownership lookup, retirement, counting and process termination remain memory and panic composition.
        """#)

        DocText(#"""
        Corrected errors are still evidence. They do not necessarily require the same immediate machine reaction as an uncorrected error, but dropping them would hide degradation and make later uncorrected events look isolated. The architecture package therefore exposes exact classification and leaves threshold policy to the owner that can retire memory or reset the machine.
        """#)

        DocText("Guest entry").docHeading(1).tocID("guest-entry")

        DocText(#"""
        The hypervisor world switch is one transparent qword state block. Guest x0 through x30 occupy the first words, followed by SP_EL0, SP_EL1, entry program counter, entry SPSR and the HCR_EL2 under which the guest runs. Every word is read on entry and written back on exit. The final words carry ESR_EL2, FAR_EL2, HPFAR_EL2 and the private vector slot that ended the run, so the hypervisor receives exact architectural evidence rather than a summary chosen by the assembly.
        """#)

        DocText(#"""
        Admission is deliberately narrow. The host must already be at EL2h in the VHE regime with every DAIF exception masked. The guest HCR keeps E2H and the AArch64 width bit set and clears TGE; the entry SPSR names AArch64 EL1h, EL1t or EL0 with illegal state clear. Anything else refuses before a guest instruction runs. The primitive does not switch floating-point, vector, memory-tagging, pointer-authentication or guarded-control-stack state: those are separate architectural banks the hypervisor must compose explicitly.
        """#)

        DocText(#"""
        During the run VBAR_EL2 names a private exit table. A synchronous guest exception, IRQ, FIQ or SError ends the run, the exit path writes back the complete guest state, restores host HCR/VBAR/TPIDR state and returns with caller-saved host registers cleared. The branch-history overwrite selected for the CPU runs before guest entry and again after exit, using a copy taken before guest-controlled state can influence the host. This boundary is machine evidence for section 23, while virtual interrupt control, stage-two ownership and device models remain hypervisor composition.
        """#)

        DocText("Probe evidence").docHeading(1).tocID("probe-evidence")

        DocText(#"""
        QEMU probes execute these boundaries directly: secondary entry, firmware idle, system reset, wired and LPI interrupt delivery, hard lockup, RAS-related decoding where emulated evidence exists and guest entry with both synchronous hypervisor-call and asynchronous timer exits. A probe proves the boundary it runs; it does not by itself prove every firmware implementation, physical power state or virtual-machine feature.
        """#)
    }
}
