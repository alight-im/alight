import DocKit

/// Conceptual subsystem page for the x64 hypervisor run paths.
@DocPage(title: "Tarwin x64 virtual CPU run paths", path: "tarwin/hv/x64-run-path")
enum TarwinX64RunPath {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin has two x64 run paths because VMX and SVM are different hardware contracts, but one machine-independent policy boundary. `VMXGuestCpu` composes VMCS state, EPT evidence, VPID freshness, APICv backing, TSC scaling, CPUID policy and event injection. `SVMGuestCpu` composes VMCB state, NPT evidence, ASID freshness, AVIC backing, the same TSC transformation and the same local-APIC authority. Neither path invents a second instruction architecture for tests: host tests replay architectural exits through the same decision code a logical processor uses.
        """#)

        DocText("One exact exit boundary").docHeading(1).tocID("exit-boundary")

        DocText(#"""
        Kernel-consumed operations never become ambiguous VMM evidence. CPUID is masked by the virtual machine's admitted feature groups; model-specific registers are divided between exact kernel-owned registers and VMM exits; control-register policy is enforced before state is committed; the in-kernel local APIC owns routing, arbitration, startup state and timer behavior. A run-control event such as cancellation, a physical interrupt or budget exhaustion is never reclassified as a guest exception. Hardware entry failure quarantines the affected vCPU rather than producing fabricated guest state.
        """#)

        DocText(#"""
        The fixed exit record is deliberately small. MMIO carries one contiguous memory effect, its width, direction, scalar data when a scalar store has one and the architectural target-register identity. Vector moves use a distinct register namespace: the scalar data word is zero and the exact vector bytes live in the stopped vCPU's standard-format XSAVE image, exposed as the vector register set. Port I/O carries its exact width, direction, count, memory address and immediate-port shape. Hypercalls carry the architectural instruction kind rather than a register ABI invented by the kernel.
        """#)

        DocText("Exception interception and machine checks").docHeading(1).tocID("exception-interception")

        DocText(#"""
        Guest-exception interception is monitor policy with architecture-exact evidence. On VMX the machine composition supplies an exception bitmap and the run path accepts an exception exit only for a vector the bitmap names; a host NMI or machine check in the same hardware reason remains run control, malformed interruption information quarantines the vCPU, #DB and #BP become the debug exit, and other vectors carry their error evidence or, for #PF, the faulting linear address. The machine-check bit is kernel-owned in both vendor compositions, never monitor authority. This mirrors the existing SVM classification instead of inventing a second vendor-specific contract. The syscall surface still has no operation by which a monitor chooses its exception bitmap; the run-path mechanism is the hardware-correct substrate for that missing domain decision, not a hidden extension of the ABI.
        """#)

        DocText("Instruction decoding is evidence, not emulation").docHeading(1).tocID("instruction-decoding")

        DocText(#"""
        An EPT or NPT data violation does not make every nearby byte device evidence. The run path decodes the stopped instruction exactly and accepts only shapes that are one serviceable memory effect. Scalar MOV-family forms include prefix, ModRM, SIB, displacement, moffs, byte-lane and sign/zero-extension behavior. String, read-modify-write and other multi-effect instructions are not compressed into one exit, because doing so would hide ordering and partial-access behavior that MMIO devices can observe.
        """#)

        DocText(#"""
        Vector decoding follows the same rule. Legacy SSE and VEX whole-image moves, scalar MOVSS/MOVSD memory forms, MOVD/MOVQ and low/high half moves are accepted only when opcode direction agrees with the hardware read/write qualification. Unmasked EVEX whole-image moves extend the same contract to AVX-512 vector lengths and vector registers zero through thirty-one. Masked EVEX remains outside this one-record contract: inactive elements are not architectural memory accesses, so representing the instruction as one contiguous range would make the VMM touch device bytes hardware never touched. Refusing that encoding is fail-closed evidence handling, not permission to emulate it approximately.
        """#)

        DocText(#"""
        A vector load completion is lane-exact. Legacy SSE loads rewrite the XMM lanes implied by the instruction; VEX and EVEX loads zero lanes to the machine's maximum vector length; low and high half moves write only their one lane. The kernel steps past the instruction only after the VMM has merged the device data into vector state. This division keeps a 512-bit move honest without pretending that the fixed scalar data word can carry it.
        """#)

        DocText("APIC acceleration remains software-authoritative").docHeading(1).tocID("apic-acceleration")

        DocText(#"""
        APICv and AVIC backing pages are architectural hardware state, not a replacement interrupt controller. Before entry Tarwin publishes the in-kernel local-APIC model into pinned backing. At an exit it imports only facts hardware committed: posted IRR bits, delivery consumption into ISR, virtualized EOI, or the completed value of an unaccelerated write. Routing and side effects are then applied exactly once in software. A target-not-running incomplete IPI is especially important: hardware may already have committed valid fixed edge-triggered IRR bits, so those bits are imported and the target is woken rather than the command being sent a second time.
        """#)

        DocText(#"""
        Intel APIC-write exits and APIC-access exits are different evidence. The former describe bytes already committed to backing, so software applies only their architectural side effect. The latter describe an access that has not completed and is decoded before emulation. AMD's trap-style backing writes are likewise instruction-complete evidence. Faulting accesses are not treated as completed writes. These distinctions are what prevent double IPIs and lost EOIs when acceleration is enabled.
        """#)

        DocText("Translation identity and time").docHeading(1).tocID("identity-time")

        DocText(#"""
        VPID and ASID values are freshness tokens, not capabilities. Each pool belongs to the physical CPU whose translations it tags; migration or generation mismatch allocates before entry, and a generation transition is valid only after the architecture's complete invalidation operation succeeds. A machine configured for tagged translation cannot enter through the older untagged path. This keeps reuse evidence tied to the exact CPU pool rather than to a number that happens to compare equal.
        """#)

        DocText(#"""
        Guest time is one transformation on both families: scale the host timestamp counter by the hardware ratio, then apply the guest's additive offset in wrapping arithmetic. VMX stores the ratio in the VMCS; SVM treats it as per-physical-processor entry state. Deadline conversion rounds forward through the inverse transformation, so a virtual timer cannot fire before the guest-visible deadline. Frequency policy therefore survives migration without changing what the guest observes.
        """#)

        DocText("Stopped-vCPU context is restorable state").docHeading(1).tocID("context-state")

        DocText(#"""
        Snapshot and migration state is not a side channel of the run loop. Once the stopped instruction has been completed, x64 register sets four and five expose the extended architectural context and the complete in-kernel local-APIC state. Extended capture assembles VMCS fields, direct MSRs, XCR0, CR2, timestamp transformation state, activity/blocking facts, pending event evidence and paravirtual record ownership; debug registers zero through three and six travel with the vCPU thread context because VMX does not make them VMCS fields. Restore is transactional at the backing boundary: input is copied and validated before any state is replaced, a refused image changes nothing, and an accepted image re-establishes timer, startup, blocking, event and clock ownership together.
        """#)

        DocText(#"""
        The bare-metal VMX monitor now carries those two sets across its mailbox on a real VMX processor. This closes the test-composition gap for extended state and local-APIC migration: a monitor can stop a vCPU, read the state, restore it and enter again through the same production capture and validation code. The vector XSAVE image remains outside that gate only because the mailbox payload is sixty-four words; the register-set implementation itself is fixed at the full standard-format image and must not be truncated to fit a transport.
        """#)

        DocText("Remaining boundary").docHeading(1).tocID("remaining-boundary")

        DocText(#"""
        These run paths are machine-independent hypervisor policy, not by themselves proof of production VM-object composition. Physical-machine acceptance still requires the booted kernel composition, private VM pins, service integration and timing evidence on reference hardware. Multi-effect x64 MMIO and sparse masked-vector MMIO remain architectural gaps in the one-contiguous-effect exit contract rather than behavior the kernel is allowed to approximate.
        """#)
    }
}
