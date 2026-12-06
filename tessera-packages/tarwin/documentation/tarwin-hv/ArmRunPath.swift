import DocKit

/// Conceptual subsystem page for the aarch64 hypervisor run path.
@DocPage(title: "Tarwin aarch64 virtual CPU run path", path: "tarwin/hv/arm-run-path")
enum TarwinArmRunPath {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        The aarch64 run path is the policy half of an EL2/VHE world switch. Hardware still owns the part only hardware can own: the register bank switch, stage-two translation, exception entry and the virtual list registers. `ArmGuestCpu` owns the machine-independent decisions immediately around that entry. It completes the exit the VMM answered, exports the architectural virtual timer, fills empty list registers from the in-kernel vGIC, enters through `ArmProcessor`, imports the hardware timer state and classifies the synchronous syndrome exactly.
        """#)

        DocText("Boundary").docHeading(1).tocID("boundary")

        DocText(#"""
        `ArmProcessor` is deliberately narrow. It exposes named EL2 syndrome, program-state, timer and list-register fields; an entry operation over x0...x30 and SP_EL1; the physical counter; exact pinned guest-memory access; device-map classification; and retry of kernel-resolvable stage-two violations. Entry reports one of four facts: a synchronous architectural trap, a host interrupt, outer cancellation or failed entry. Host interrupts and cancellation are run-control facts, never guest exceptions. Failed entry is processor or machine-state corruption and quarantines the vCPU rather than being reclassified as a guest error.
        """#)

        DocText(#"""
        This boundary serves two implementations with one policy. A logical CPU running at EL2 uses the architectural system registers and `eret`. Host tests replay the same architectural syndromes. The tests therefore exercise completion order, PC movement, interrupt publication, timer ownership and MMIO sign extension rather than a parallel software architecture invented for testing.
        """#)

        DocText("Architectural state owned by the kernel").docHeading(1).tocID("kernel-owned")

        DocText(#"""
        The virtual timer is architectural state even when hardware accepts its registers directly. The run path exports CNTVOFF, CNTV_CVAL and CNTV_CTL before entry and imports them after exit, then recomputes the virtual timer PPI as a level input to the vGIC. Trapped CNTV_TVAL/CVAL/CTL and CNTFRQ accesses are consumed in the kernel with their architecturally specified wrapping, sign-extension and read-back behavior. Other system-register accesses remain exact system-register exits for the VMM.
        """#)

        DocText(#"""
        Interrupt delivery is also kernel-owned. Before each entry the run path asks the vGIC for the highest deliverable interrupt and activates it into an empty virtual list register, repeating while both interrupts and empty registers remain. Activation and the LR write form one controller-side transition. If the bank is full the interrupt remains pending in controller state; no priority is consumed by a failed or impossible injection.
        """#)

        DocText("Completion discipline").docHeading(1).tocID("completion")

        DocText(#"""
        The saved program counter names the trapped instruction for MMIO, forwarded hypercalls and delegated system-register accesses. The kernel does not advance it when reporting those exits; register set 2 records the architectural instruction length and the next run applies the VMM's completion. An MMIO load without a supplied value cannot enter. When a value is supplied, the AArch64 syndrome's access size, sign bit and destination-register width determine the exact register result before the program counter advances.
        """#)

        DocText(#"""
        WFI is different because the kernel completes it as a no-op before reporting the wait: its saved PC is already beyond the instruction and no reply is owed. A WFI trap with an interrupt already pending does not sleep at all. This distinction is what prevents a wake that raced the exit boundary from being lost while preserving the specification's wait exit when no interrupt is pending.
        """#)

        DocText("Hypercalls and paravirtual state").docHeading(1).tocID("hypercalls")

        DocText(#"""
        Every HVC is first classified architecturally. Tarwin's SMCCC identity, version, feature discovery, steal-time-address, kick and yield calls are completed in registers inside the kernel. PSCI and foreign vendor calls remain hypercall exits; the kernel does not guess power-state effects on behalf of a VMM. Kick and yield are reported as scheduler effects to the machine owner, and yield voluntarily ends the current slice after completing the call.
        """#)

        DocText(#"""
        Arm PV_TIME steal time uses the machine-supplied per-vCPU record address. The run path charges time only while the stopped vCPU is runnable but lacks a processor, publishes the Arm record format atomically, and disables publication if the guest corrupts reserved record fields. Idle time at WFI is not stolen time.
        """#)

        DocText("Failure behavior").docHeading(1).tocID("failure")

        DocText(#"""
        Stage-two data aborts first offer the access to the kernel's mapped-memory resolver, covering write tracking without a VMM round trip. Unresolved accesses must decode as scalar little-endian AArch64 MMIO with valid IL/ISV syndrome, alignment, access size and device ownership. Anything else is an exact exception exit carrying the syndrome as evidence, not a fabricated MMIO transaction. Unknown synchronous traps follow the same fail-closed rule. Malformed state therefore stops at a boundary with evidence rather than silently mutating the guest.
        """#)
    }
}
