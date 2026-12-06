import DocKit

/// Conceptual documentation for activating x64 virtualization host modes.
@DocPage(title: "x64 virtualization activation", path: "tarwin/arch-x64/virtualization-activation")
enum X64VirtualizationActivationGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        x64 feature admission and x64 guest execution are separated by a machine-state transition that is easy to overlook. CPUID and the VMX capability MSRs can prove that virtualization is present while the current CPU still cannot execute VMXON, VMRUN or either guest-entry primitive. The architecture package owns that transition for the two mandatory hardware forms: Intel VMX root operation and AMD SVM host mode. The hypervisor package owns VMCS/VMCB construction, scheduling and guest policy; this page describes only the architectural host-mode boundary.
        """#)

        DocText("Why activation is cold-start evidence").docHeading(1).tocID("cold-start")

        DocText(#"""
        Both transitions are deliberately cold-start only. A CPU with CR4.VMXE already set, IA32_FEATURE_CONTROL locked with VMX disabled, VM_HSAVE_PA already nonzero or EFER.SVME already set is not a clean machine awaiting Tarwin activation. It is either firmware refusal or evidence that another owner has already used the mode. The architecture surface refuses to adopt or overwrite that state because it cannot prove what machines, interrupts or guest objects depend on it.
        """#)

        DocText(#"""
        An unlocked IA32_FEATURE_CONTROL is different: no VMX instruction can yet have depended on a locked firmware decision. Activation publishes exactly lock plus VMX-outside-SMX enable, preserving unrelated SMX and feature ownership bits, then requires readback equality before touching CR4. Once firmware locks the bit off, the refusal is terminal for the boot and no software retry can repair it.
        """#)

        DocText("VMX activation and teardown").docHeading(1).tocID("vmx")

        DocText(#"""
        VMX activation validates that the caller's VMXON backing is exactly one nonzero, 4 KiB-aligned page inside the effective VMX physical-address width. That width is the discovered host width narrowed to 32 bits when IA32_VMX_BASIC bit 48 says the implementation restricts VMX structures to low memory. The basic MSR must also report the TRUE control capability, write-back VMCS memory and a nonzero architectural region size no larger than Tarwin's pinned page. The operation rereads the live basic MSR and refuses when it differs from the admission image, so a cross-CPU or late machine-state mismatch cannot silently inherit stale evidence. Activation writes the 31-bit revision identifier into the first dword of that page. Bit 31 of the basic MSR is hardware VMCS-shadowing capability evidence and is never part of an ordinary region identifier, so the architecture masks it out of the revision while preserving it exactly as `supportsVMCSShadowing` for nested-machine admission. Only after feature-control and CR4.VMXE publication prove their readbacks does the operation execute VMXON.
        """#)

        DocText(#"""
        VMXON and VMXOFF are separate assembly instructions because their architectural result is not a boolean. They distinguish success, VMfailInvalid and VMfailValid. Activation returns that exact result when it reaches the instruction. If VMXON fails after CR4.VMXE was set, the architecture deliberately leaves VMXE as partial-transition evidence. Clearing it while guessing whether the CPU was already in root operation can itself be invalid; boot composition treats the CPU as inadmissible instead of hiding uncertainty.
        """#)

        DocText(#"""
        Deactivation is the opposite exact sequence: VMXOFF must succeed before CR4.VMXE may be cleared. `x64DeactivateVMX` reports whether VMXOFF itself failed or the control publication failed; neither is proof that the machine is safe to reuse. The caller owns quarantine or CPU-offline policy. Activation and SVM publication similarly distinguish a pre-access refusal from named partial transitions (`featureControlPublicationFailed`, `controlPublicationFailed`, `hostStatePublicationFailed` or `svmePublicationFailed`). The GuestEntryProbe now executes the same VMXON and VMXOFF assembly objects used by the kernel, rather than maintaining probe-private instruction copies.
        """#)

        DocText("SVM activation").docHeading(1).tocID("svm")

        DocText(#"""
        SVM activation is simpler architecturally but has the same ownership boundary. VM_HSAVE_PA names the pinned page in which the host state not switched by VMRUN is saved and restored. The address must be a nonzero aligned page whose whole extent fits the discovered host physical-address width. Tarwin requires the MSR to be zero and EFER.SVME clear before activation, publishes the host page, proves that readback and only then sets EFER.SVME with a second readback gate.
        """#)

        DocText(#"""
        This ordering keeps the machine fail-closed. If the host-save page cannot be published exactly, SVME is never enabled. If SVME publication fails, the CPU has not acquired the mode even though VM_HSAVE_PA now names a page; that partial state is boot-failure evidence. The page remains pinned for as long as SVM is enabled because every VMRUN depends on it independently of any one guest's VMCB.
        """#)

        DocText("Boundary with hypervisor composition").docHeading(1).tocID("composition-boundary")

        DocText(#"""
        Activation does not create a VMCS or VMCB, choose nested paging, select ASIDs, program posted interrupts, load guest state or decide when a guest may run. Those remain tarwin-hv and composition responsibilities. Conversely, a validated VMCS or VMCB is insufficient on a CPU that never crossed this activation boundary. Requiring the distinction prevents a composition from treating QEMU's hidden setup, firmware state or probe-local assembly as production machine evidence.
        """#)

        DocText(#"""
        Host tests prove feature-control classification, revision masking, address-width edges and result encodings across every supported width from 32 through 52 bits. The target VMX probe proves the exact VMXON/VMXOFF instruction objects in a real VM-entry round trip. The target SVM probe now follows activation's cold-start ownership checks, publication order and readbacks before proving the VMRUN object, although it remains an assembly probe rather than a call into the freestanding Swift wrapper. Neither test substitutes for machine-wide admission or the hypervisor's own VM object validation.
        """#)
    }
}
