import DocKit

/// Conceptual guide to aarch64 FEAT_NV2 nested virtualization support.
@DocPage(title: "aarch64 nested virtualization", path: "tarwin/arch-aarch64/nested-virtualization")
enum TarwinAarch64NestedVirtualizationGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        FEAT_NV2 lets an aarch64 machine present virtualization control to a guest hypervisor without making the outer kernel imitate every system-register access in software. The architecture has two distinct parts: HCR_EL2 chooses how the lower exception level's hypervisor context is virtualized, and VNCR_EL2 names a memory image to which selected EL2 and virtualization-control register accesses are redirected. Tarwin's architecture package owns those encodings exactly; the hypervisor owns translation, shadowing, entry and reflection policy.
        """#)

        DocText("HCR composition").docHeading(1).tocID("hcr-composition")

        DocText(#"""
        Tarwin exposes only the memory-backed NV2 form. When the guest's virtual HCR has NV set, the physical control value must also have NV2; silently using the older trap-only behavior would not implement the same machine contract. NV1 is not a convenience bit. While the outer world runs below virtual EL2 it remains guest-published control. When execution enters virtual hypervisor context, the physical NV1 form is selected from the virtual hypervisor's E2H choice: a virtual hypervisor without E2H needs the architectural translation form, while one with E2H does not.
        """#)

        DocText(#"""
        Physical control is composed from two authorities. Host control carries the outer run regime and trap policy. Guest control carries the virtual hypervisor's published policy. TGE, the API/APK pointer-authentication load controls and FIEN are never copied from the guest into physical control: TGE would destroy the EL1 execution form used for the virtual hypervisor, key application is host load-time state, and fault injection is host authority. Delayed trap configuration is copied only while TWE is active, so an inactive guest control cannot delay host traps invisibly. In virtual hypervisor context NV, NV2, AT and TTLB are mandatory host mechanisms, with NV1 again selected by virtual E2H.
        """#)

        DocText("System-register traps").docHeading(1).tocID("system-register-traps")

        DocText(#"""
        A trapped MRS or MSR is decoded only from an ESR whose class is the AArch64 system-instruction trap, whose instruction length is 32 bits, whose ISS reserved bits are zero and whose ISS2 and upper register bits are zero. The decoded selector preserves the real op0/op1/CRn/CRm/op2 fields, the transfer register and the read/write direction. Values outside that exact shape are not unknown nested registers; they are malformed trap evidence and cannot drive control-page access.
        """#)

        DocText(#"""
        The same strictness applies to trapped exception returns. The architectural syndrome distinguishes plain ERET from the authenticated ERETAA/ERETAB family, but not the two authenticated instructions from one another; reserved combinations remain malformed evidence. The hypervisor needs this exact evidence to make the transition into and out of virtual hypervisor context. Treating a reserved encoding as a successful return would corrupt the machine state machine.
        """#)

        DocText("The VNCR image").docHeading(1).tocID("vncr-image")

        DocText(#"""
        VNCR_EL2 addresses a 4 KiB architectural memory image. The package publishes the complete assigned register map used by Tarwin: the virtual translation registers, EL1 control windows, timers, interrupt-controller list and active-priority registers, fine-grained trap controls, RAS virtual error state, statistical-profiling and trace controls, permission registers and MPAM controls. Each raw value is the byte offset of one naturally aligned qword. Holes are unassigned on purpose and never decode to a neighboring register.
        """#)

        DocText(#"""
        The architecture treats VNCR_EL2 as an address to which byte displacements are added. Zero, alignment and translation width are not invented as scalar-encoding restrictions, although the active translation and memory alignment rules still govern every resulting access. When interpreted as a virtual address the register uses bit-48 sign extension. The package canonicalizes that representation exactly and rejects only arithmetic in which the 4 KiB displacement space would wrap the machine word. Scalar validation does not say whether the base is a guest virtual address, an intermediate physical address or a host mapping, and it does not prove the translation exists or remains valid.
        """#)

        DocText("Ownership boundary").docHeading(1).tocID("ownership-boundary")

        DocText(#"""
        Translating VNCR_EL2 through the virtual hypervisor's EL2&0 tables is one of the hard parts of real nested virtualization. A translation can change after a guest TLB invalidation, a stage-two mapping can be withdrawn, and a permission answer can differ for read and write. Those are dynamic hypervisor facts. The architecture package therefore stops at exact control composition, trap decoding, register identity and address arithmetic. It does not pretend that a validated base is pinned memory, nor does it construct shadow stage-two translations or enter an inner guest.
        """#)

        DocText(#"""
        This boundary is what makes the primitive safe to compose. A hypervisor can resolve the VNCR image through the guest hypervisor's own translation regime, install the resulting machine mapping for the duration of an outer entry, and use the package's exact inverse lookup to service accesses the hardware did not redirect. It must still prove translation lifetime, synchronization, inner-entry authority, exit reflection and vCPU serialization. Those proofs are section 23 hypervisor composition, not a bit pattern that can be hidden inside the architecture package.
        """#)
    }
}
