import DocKit

/// Conceptual subsystem page for Tarwin's hypervisor object model, feature
/// admission and virtual interrupt delivery.
@DocPage(title: "Tarwin hypervisor object and admission model", path: "tarwin/hv/model")
enum TarwinHypervisorModel {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin exposes virtualization as kernel objects with a typed train-private syscall surface. A virtual machine is the resource and protection boundary; a virtual CPU is an owned execution object within it. The VMM never fabricates machine capability. Creation policy is evaluated by the kernel from three independent inputs: the caller's entitlement and object/resource capacity, the machine-wide intersection of processor evidence, and the exact guest configuration being requested. This separation is what keeps userspace flexibility from becoming a security claim.
        """#)

        DocText("Objects and ownership").docHeading(1).tocID("objects")

        DocText(#"""
        `VirtualMachine.create` carries architecture, guest physical address width, CPU feature set, interrupt-controller kind, confidential mode and nested virtualization in one immutable admission input. Address width is limited to the architecture-independent create contract before architecture policy runs; the interrupt controller must be the architectural controller for the architecture (`vGICv3+ITS` on aarch64, local APIC on x64 and AIA/IMSIC on rv64). Memory mappings and dirty logging are operations on the machine object. A vCPU has one creator thread, one run owner and independent request-exit state, so cancellation is race-free against an entry that is already in the architecture run loop.
        """#)

        DocText(#"""
        The machine limit and vCPU limit are capability envelopes, not performance tuning knobs. A machine is admitted only while fewer than the architectural machine-object bound is live, and a vCPU object is admitted only below the architectural vCPU-object bound. These bounds are fixed by the ABI so resource exhaustion has deterministic behavior instead of depending on the processor count of the host used for testing.
        """#)

        DocText("Feature-set meaning").docHeading(1).tocID("features")

        DocText(#"""
        The CPU feature word is not a bag of implementation bits. On x64 it is the closure defined by `X64GuestFeatures`; on aarch64 it is `ArmGuestFeatures`; on rv64 it is `RVGuestFeatures`. Unknown groups are malformed input. A group that lacks the architectural state it depends on is also malformed input: MTE3 cannot exist without MTE2, and the exposed SME2 profile cannot exist without SVE2's vector state. Only after this closure validation does the kernel ask whether the machine-wide host intersection contains the requested closure.
        """#)

        DocText(#"""
        This gives callers two distinct, testable answers. `.invalid` means the request cannot have a coherent architecture meaning on any host. `.featureUnavailable` means the request is coherent but the current machine cannot prove it everywhere. Machine control capabilities that the specification treats independently — direct interrupt injection, nested virtualization and confidential isolation — remain outside the CPU feature groups, preventing a CPU feature bit from silently implying a hypervisor or memory-isolation capability.
        """#)

        DocText(#"""
        Every optional host capability is intersected across all processors before admission. Heterogeneous evidence is never used to admit a machine that could migrate a vCPU onto a processor missing part of the promised contract. Nested virtualization has the stricter requirement of a single uniform nested-control architecture machine-wide: aarch64 FEAT_NV2, x64 VMX VMCS shadowing, x64 nested SVM or rv64 nested-H evidence cannot be mixed within one logical machine.
        """#)

        DocText("Interrupt controller in the kernel").docHeading(1).tocID("interrupt-controller")

        DocText(#"""
        The kernel owns the architectural interrupt controller because delivery is part of vCPU execution, not a device emulation detail left to userspace. On rv64 that controller model includes IMSIC guest interrupt files. The file has pending and enabled bitmaps for identities 1 through the configured last identity, with zero reserved. The lowest pending-and-enabled identity strictly below the threshold is selected; a zero threshold means no priority ceiling. Delivery enable gates only the outgoing interrupt line, never TOPI visibility or claims.
        """#)

        DocText(#"""
        The rv64 indirect-register interface preserves the architecture's exact pairing and read-modify-write behavior. EIDELIVERY is selector `0x70`, EITHRESHOLD selector `0x72`, EIP registers begin at `0x80` and EIE registers at `0xc0`. On a 64-bit file an EIP/EIE indirect access names an even register and covers that register plus the adjacent odd register as one 64-bit pair. An odd register number is invalid. Writes are masked bit-for-bit; bit zero of the first pair is read-only zero because interrupt identity zero is reserved. This bit-level behavior matters because the file is architectural state that nested guests may inspect and modify.
        """#)

        DocText(#"""
        TOPEI is not a selectable indirect register. Its payload repeats the selected identity in the identity and priority fields because IMSIC priority is the identity itself. A read has no side effect; a write with any nonzero write mask claims the currently selected identity even if the data being written is zero. Reset clears delivery control, threshold and enable bits while retaining pending edges already accepted from message-signalling writes. This is the observable behavior a guest depends on when it reprograms the file after a device reset.
        """#)

        DocText("x64 APIC backing pages").docHeading(1).tocID("apic-backing")

        DocText(#"""
        APICv/AVIC backing pages are hardware-owned architectural state, not a second software interrupt controller. On AMD AVIC the backing page can receive IRR bits while a target is entered and can hold the completed value of an unaccelerated APIC write. Tarwin keeps routing, arbitration, startup-IPI state and timer behavior in the in-kernel local-APIC model, then imports only the facts hardware has committed at the exit boundary. This prevents the most important posted-interrupt race: once hardware has written an IRR bit for a target that is not running, software must wake that target but must never execute the same IPI command again.
        """#)

        DocText(#"""
        The backing-page map is machine-owned pinned storage indexed by vCPU. Pages must be nonzero, naturally aligned and distinct; malformed backing evidence fails the affected vCPU rather than silently dropping an interrupt. AVIC incomplete-IPI failures remain split by cause. Invalid type and invalid target mean hardware consumed nothing, so software may route the complete command once. Target-not-running means hardware already committed valid fixed edge-triggered IRR bits, so Tarwin imports exactly those bits and reports the wake. An invalid backing page is machine-state corruption and terminates the vCPU.
        """#)

        DocText(#"""
        Unaccelerated backing-page accesses preserve AMD's trap/fault distinction. Trap writes are instruction-complete when the exit occurs; the kernel reads the completed architectural value and applies its side effects exactly once. Fault accesses are decoded as scalar MOV-family instructions and completed as reads or writes against the same software APIC register model. Vector moves and multi-effect instructions remain outside the accelerated path's scalar authority and fail closed rather than inventing a memory effect.
        """#)

        DocText("Dirty memory and run exits").docHeading(1).tocID("dirty-memory")

        DocText(#"""
        Dirty memory is exposed to the typed syscall train as a little-endian bitmap of exact page order, with at most the bounded scratch-word capacity of the machine call. Internal ring or radix evidence may be richer, but the ABI contract remains bitmap-only; no user-visible object depends on a hardware-specific dirty format. Run exits carry the machine-independent reason plus a typed payload for MMIO, port I/O, hypercall or vector state. Architecture decoding may classify shutdown, reset, wait, cancellation and emulation failures, but malformed architectural syndromes are rejected rather than guessed.
        """#)
    }
}
