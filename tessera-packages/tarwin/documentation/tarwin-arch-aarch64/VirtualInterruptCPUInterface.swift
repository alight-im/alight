import DocKit

/// Conceptual guide to the virtual GICv3 CPU-interface architecture boundary.
@DocPage(title: "aarch64 virtual interrupt CPU interface", path: "tarwin/arch-aarch64/virtual-interrupt-cpu-interface")
enum TarwinAarch64VirtualInterruptCPUInterfaceGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin's aarch64 hypervisor boundary treats the virtual interrupt CPU interface as architectural machine state, not as a shadow array whose bits are useful merely because Linux happens to tolerate them. A vCPU enters lower exception levels only after its list registers, virtual machine control, hypervisor maintenance control, active priorities and interrupt identifier widths are consistent with the physical CPU that will execute ICH_LRn_EL2. The architecture package owns the exact encodings and arithmetic; the virtual distributor, ITS, device-assignment and vCPU scheduler own the proofs that choose the interrupts.
        """#)

        DocText("Machine evidence before policy").docHeading(1).tocID("machine-evidence")

        DocText(#"""
        ICH_VTR_EL2 is evidence, never a requested configuration. Its list-register count, priority width, preemption width and virtual interrupt identifier width are decoded before any list register is admitted. The baseline architectural form admits sixteen to thirty-two bits of virtual INTID encoding only in the architectural width encodings, five to seven preemption bits, five to eight priority bits and at most sixteen list registers; reserved upper encodings are malformed machine evidence rather than room for private experimentation. Preemption width may not exceed priority width. Feature booleans are also polarized exactly: nV4 means the GICv4 virtual-CPU interface is absent, so Tarwin publishes the affirmative GICv4 capability only when that bit is clear.
        """#)

        DocText(#"""
        Machine-wide evidence is the intersection of every CPU that may execute the vCPU. Widths use minima and support bits use conjunction. Publishing a wider bank after migrating from a sixteen-register CPU onto an eight-register CPU would not be a compatibility feature; it would silently abandon interrupt state. Heterogeneous CPUs that cannot agree on representable priorities or preemption geometry must not share one canonical vCPU bank.
        """#)

        DocText("List registers are indexed state").docHeading(1).tocID("list-registers")

        DocText(#"""
        ICH_LRn_EL2 state uses the architectural fields exactly: virtual interrupt identifier in the low word, hardware-backed physical identifier or software end-of-interrupt maintenance evidence around bit forty-one, priority byte, group ownership, hardware backing and the two-bit invalid/pending/active/pending-and-active state. Reserved bits are not carried forward. Invalid state does not erase the rest of a real machine register: a software-backed invalid register with EOI set is precisely the maintenance evidence the hypervisor must fold after guest completion. Tarwin preserves that payload, keeps the slot out of ELRSR empty evidence and new injection until that evidence is consumed, and does not treat it as a live interrupt identity for duplicate detection.
        """#)

        DocText(#"""
        The canonical bank keeps holes at their architectural indices. ELRSR evidence is positional, and compaction behind a stopped or resident vCPU would change which register hardware, maintenance logic and migration state mean by the same index. Installing a new interrupt searches the fixed implemented bank for the first empty index; unimplemented indices must remain zero and nonzero evidence there proves a foreign machine shape. Folding machine readback is all-or-nothing because a half-updated interrupt bank is worse than explicit corruption evidence.
        """#)

        DocText(#"""
        Width and priority canonicalization are separate from raw decode. A well-formed architectural encoding can still be inadmissible on the current machine if its virtual identifier exceeds ICH_VTR's width or if unimplemented low priority bits are nonzero. The architecture does not round those values, because rounding changes interrupt ordering and can convert two distinct injected events into the same machine priority.
        """#)

        DocText("VMCR and maintenance control").docHeading(1).tocID("vmcr-maintenance")

        DocText(#"""
        ICH_VMCR_EL2 carries the virtual priority mask, group binary points, end-of-interrupt mode, common binary point, FIQ/acknowledge behavior and virtual group enables as independent architectural fields. Group-one's effective binary point follows VCBPR exactly: it uses the incremented group-zero value unless that value is already saturated. Guest binary-point writes are clamped against the implementation minimum in the architectural direction instead of being masked into a different comparison width.
        """#)

        DocText(#"""
        ICH_HCR_EL2 deliberately separates writeable maintenance control from machine-maintained EOIcount. A composition can replace interrupt-enable and trap controls without accidentally rewriting the count the virtual interface maintains. Group transition maintenance controls are admitted only when ICH_VTR reports TDS; reserved HCR and VTR positions remain malformed evidence rather than private feature space. ICH_MISR_EL2 remains evidence of the corresponding maintenance conditions; it is not a second independent delivery mechanism software may reorder.
        """#)

        DocText("Acknowledgement arithmetic").docHeading(1).tocID("acknowledgement")

        DocText(#"""
        The acknowledge helper models only the architectural decision boundary. It scans pending-only list registers in index order, excludes disabled or wrong-group candidates, applies the virtual priority mask and compares the candidate's preemption priority with the running active priority. Priority arithmetic uses the group-specific binary point: subpriority bits are zeroed, numerically lower values remain higher priority, and active-priority bits are positioned after scaling by the machine's minimum binary point. An acknowledge transition is atomic: either the list register becomes active and the corresponding priority bit exists, or both banks remain unchanged and the result is the architectural spurious completion.
        """#)

        DocText(#"""
        End-of-interrupt state follows the same architectural ordering. A special identifier is ignored before any state transition; otherwise EOIR drops the highest active priority before interpreting the written identifier. In separate-deactivation mode a non-LPI then remains active until DIR, while combined mode or an LPI can complete list-register deactivation immediately. Missing non-LPI active evidence increments the machine's EOIcount condition in combined mode and defers that condition to DIR in split mode, missing LPI evidence does not, and mismatched group or preemption evidence leaves the active register intact. A hardware-backed deactivation exposes its exact physical interrupt identifier as an obligation of the composition boundary rather than pretending that the architecture package owns device state. The package still does not deliver the physical interrupt, mutate virtual distributor pending state, serialize a shared interrupt line or decide whether the exception is FIQ or IRQ.
        """#)

        DocText("Composition boundary").docHeading(1).tocID("composition-boundary")

        DocText(#"""
        The virtual distributor and ITS decide which virtual interrupt exists; this CPU-interface surface proves only how that interrupt can be represented and acknowledged. Direct injection changes the source of pending state, not the need for exact machine evidence: a GICv4.1 vPE residency or ITS command can accelerate delivery only after the same list-register, maintenance-control and priority invariants are established. A virtual interrupt controller that cannot prove those invariants must remain absent from guest entry rather than exposing a partially programmed ICH bank.
        """#)

        DocText(#"""
        On aarch64 the package also owns the privileged register-transfer primitive used by a serialized EL2 composition: exact ICH_VTR/VMCR/HCR/MISR/EISR/ELRSR access, indexed ICH_LRn access and group-selected ICH_AP0Rn/ICH_AP1Rn access. Those primitives deliberately do not imply vCPU residency. The caller must already own the local CPU, disable or serialize the vCPU correctly, order VMCR, active-priority, list-register and HCR publication, and fold maintenance evidence before reusing state. Machine access therefore remains small and exact while residency, virtual redistributor ownership and physical backing stay with the hypervisor composition that can prove their ordering.
        """#)

        DocText("GICv4.1 direct injection").docHeading(1).tocID("direct-injection")

        DocText(#"""
        Direct injection is an additional exact machine contract rather than an escape from the CPU-interface invariants. VMAPP associates a vPE with a redistributor and its pending/configuration tables, VMAPTI or VMOVI associates translated events, VMOVP moves the vPE when the machine proves the single-command form, and VSYNC is command-completion evidence. Those commands do not make a virtual interrupt well-formed: the virtual interrupt identifier, group and priority still have to satisfy the same machine-wide vCPU-interface evidence before direct delivery can be trusted.
        """#)

        DocText(#"""
        Residency is split at the architectural boundary. Writing GICR_VPENDBASER.Valid with VPEID and group-enable bits is local publication to a redistributor; it is not proof that every ITS has accepted VMAPP or that migration is complete. Parking is polarized state, not a zero register. The live deschedule is a clean-resident read-modify-write transition after the initial Dirty scan has completed: Valid is cleared while the resident vPE and group fields are preserved. A blocked vCPU clears PendingLast and requests its default doorbell with the DB bit. A preempted but runnable vCPU sets PendingLast instead, so ordinary loss of the CPU cannot consume a doorbell interrupt. Dirty and PendingLast in later readback are completion evidence the scheduler must interpret with its own bounded deadline; they are never folded silently into the write encoder.
        """#)

        DocText(#"""
        Virtual SGIs use their own vPE-indexed machine state. They have one machine-evidence requirement beyond vLPI direct injection: the CPU-interface GICv4.1 feature must be present in the machine-wide processor-feature intersection before a VSGI command is admitted. A VSGI command carries one of sixteen architectural interrupt numbers, the four-bit high nibble of the priority byte, group and enable. The architecture package refuses a priority whose low nibble is nonzero because truncating it would silently change interrupt ordering. A non-clearing command changes configuration while preserving pending state; a clearing command clears pending state while preserving configuration, so no encoder pretends one command performs both transitions. GITS_SGIR is the trigger register, GICR_VSGIR selects the vPE whose GICR_VSGIPENDR state is being sampled, and Busy means the sample is progress evidence rather than a stable answer. INVDB is the only direct-injection command that invalidates cached doorbell state for the vPE; it is not interchangeable with vLPI invalidation.
        """#)
    }
}
