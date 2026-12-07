import DocKit

/// Conceptual architecture guide for the aarch64 layer-zero Tarwin package.
@DocPage(title: "Tarwin aarch64 architecture", path: "tarwin/arch-aarch64")
enum TarwinAarch64ArchitectureGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        `tarwin-arch-aarch64` is the layer-zero architecture package for Tarwin on 64-bit Arm. It owns the architectural facts that must be exactly right before any kernel composition can run: processor feature admission, the EL2&0 host regime, translation descriptors, exception and context layouts, cache and TLB maintenance, interrupt-controller encodings, timers, firmware calls and the small amount of assembly that crosses a privilege or world boundary. It does not own scheduling policy, memory policy, device policy or hypervisor policy; those compositions consume exact primitives and evidence from this package.
        """#)

        DocText(#"""
        The package is written for Tarwin's fixed host regime. The kernel runs at EL2h with VHE active, not as an EL1 guest of its own hypervisor machinery. User execution is EL0 and guests of a virtual machine are lower-exception-level worlds entered through an explicit hypervisor boundary. This distinction matters throughout the package: host lazy-vector control is CPACR_EL1 rather than CPTR_EL2, deadlines use the EL2 physical timer, user page permissions use the stage-one permission indirection selected for the EL2&0 translation regime, and guest entry must preserve the host's E2H/TGE contract rather than treating HCR_EL2 as a blank register.
        """#)

        DocText("Design rule: evidence, never hope").docHeading(1).tocID("evidence-never-hope")

        DocText(#"""
        Every primitive distinguishes three kinds of input. Architectural evidence is a register or firmware answer whose encoding is preserved exactly; admission evidence is a checked subset needed before a feature may be used; composition evidence is ownership proved by the caller, such as pinned pages, contiguous physical backing or an installed per-CPU block. Reserved encodings, malformed firmware answers, partial writes and impossible ownership are fail-closed results. The package never rounds an address into a cache line, a page, an ASID width or a vector length silently, because doing so would make an incorrect machine operation look like a successful one.
        """#)

        DocText(#"""
        Freestanding entry points are small and deliberate. Swift validates shape and policy-independent architectural facts, while assembly performs only the operations whose ordering or register access cannot be expressed in Swift. When a result is machine-visible the primitive proves it by readback where the architecture makes readback meaningful. When the architecture has transient or permanent failure evidence, the primitive exposes that evidence rather than inventing retries; retry timing and loss-of-source policy belong to composition.
        """#)

        DocText("Major surfaces").docHeading(1).tocID("major-surfaces")

        DocText(#"""
        Processor admission folds identification-register evidence across every online CPU. MIDR_EL1 is decoded as the complete implementer, variant, architecture-encoding, part and revision identity consumed by the train-versioned CPU mitigation table; unknown implementer or part evidence is not a decode failure because the security table must make that refusal itself. Mandatory properties use conjunction, optional machine-wide properties use intersection and widths use minima, so the published machine is only what can be programmed identically on every core. Heterogeneity is not hidden: unsupported mandatory evidence stops the machine, while optional features simply remain absent.
        """#)

        DocText(#"""
        Execution state covers machine contexts, trap frames, exception syndromes, first-entry state, kernel thread stacks, exception stacks and per-CPU control. Per-CPU control also carries the dense logical-processor identity and native-probe helper-frame publication used by the probe architecture boundary; trap dispatch can redirect a dispatcher-proved kernel hit to recovery without reclassifying it as ordinary kernel text. The layouts are architecture contracts shared with entry assembly and tested for parity. They are not convenience structures that may be reordered by a compiler or a caller.
        """#)

        DocText(#"""
        Translation covers the fixed 16 KiB granule EL2&0 stage-one regime, user roots with ASIDs, kernel upper-half translation, direct-map blocks, permission indirection and overlay state, hardware update bits, live table edits and exact TLB invalidation. FEAT_LPA2 is explicit machine evidence that changes the encoding format; it is never guessed from a large physical address.
        """#)

        DocText(#"""
        Interrupts cover the mandatory GICv3 CPU interface, redistributors, distributor state, wired interrupts, SGIs used as kernel IPIs, LPI tables, ITS command encoding and the pseudo-NMI priority plan. The priority mask, not DAIF, is the ordinary-interrupt critical-section mechanism once that plan exists, so watchdog and profiling evidence can still reach a CPU inside ordinary interrupt exclusion.
        """#)

        DocText(#"""
        Time and diagnostics cover the physical counter, EL2 physical timer, user counter grants, instruction metering, hard-lockup PMU evidence, machine-wide counter capability intersection, exact shared-overflow routing, generic watchdog frames, RAS error records, machine-check syndrome classification and self-hosted debug registers. Performance-sample capture includes both bounded frame-pointer chains and, when guarded control stacks are in force, bounded live-GCS return-entry chains selected from the interrupted frame's user EL0 or kernel EL2 pointer. Statistical profiling adds exact SPE discovery, machine-wide operational intersection, record decoding and the ordered profiling-buffer PPI route. These surfaces expose architectural facts; accounting, escalation and service publication remain in the owning kernel packages.
        """#)

        DocText(#"""
        Firmware and power cover PSCI CPU_ON, affinity-info and CPU_SUSPEND transactions, system reset and firmware interrupt discovery from device trees or ACPI. Firmware is treated as untrusted evidence with exact return contracts. A malformed answer is never retried into a different meaning, and a non-retentive idle transition carries the complete restoration context needed to return as the same logical CPU.
        """#)

        DocText(#"""
        Hypervisor support covers exact stage-two control/VMID publication, canonical table and leaf descriptor construction and decoding, bounded architectural table walking, invalidation geometry, hardware dirty-state structure consumption, guest architectural timer state and access trapping, the guest-entry state contract and FEAT_NV2 primitives. The guest run primitive exchanges one transparent qword block containing guest integer state, stack and exception-return state, HCR_EL2 and exact exit syndrome evidence. It enforces the VHE host regime and implemented AArch64 lower exception levels before entry, runs the branch-history overwrite selected for the CPU and returns with host control state restored. Timer support keeps CNTHP as host state while modeling the lower-level CNTV/CNTP frames, CNTVOFF, CNTHCTL trap/permission polarities and per-guest CNTKCTL event/access state exactly; capture ordering, interruption injection and migration remain hypervisor serialization proofs. Nested virtualization support decodes system-register and exception-return traps strictly, composes the memory-backed NV/NV1/NV2/AT/TTLB control forms without guest authority over host-only bits and publishes the complete architectural VNCR register-image encoding used by this package; translation, pinning, inner-entry and reflection remain hypervisor composition proofs. Arm CCA support turns machine-wide FEAT_RME detection into exact RMI version and feature evidence, validates command geometry before secure-monitor invocation, preserves eight-register RMI results and publishes exact creation/run parameter granule codecs; confidential-guest exposure additionally requires hypervisor delegation, measurement and lifecycle proofs.
        """#)

        DocText("Safety boundary").docHeading(1).tocID("safety-boundary")

        DocText(#"""
        Public unsafe entry points state their ownership invariant at the point of use. An address is never evidence by itself: the caller must prove pinning, alignment, size, physical contiguity where the assembler or hardware walks memory, exclusion from user and DMA aliases, and CPU ownership where a per-CPU register makes memory implicitly current. Validation helpers are total so kernel composition can test malformed inputs without executing privileged instructions.
        """#)

        DocText(#"""
        Probes under `tests/*Probe` execute real instruction boundaries on QEMU: entry, secondary CPU start, exceptions, context switches, cache maintenance, TLB operations, interrupt delivery, IPIs, firmware idle, memory tagging, guarded control stacks, kernel floating point, debugging and guest entry. They are machine evidence for the boundary they execute, not a substitute for the complete section 34 conformance suite or physical-hardware acceptance.
        """#)
    }
}
