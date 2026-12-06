import DocKit

/// Conceptual documentation for rv64 control-flow integrity, user entry and
/// hypervisor execution.
@DocPage(title: "rv64 control flow and hypervisor boundary", path: "tarwin/arch/rv64/control-flow-hypervisor")
enum TarwinArchRv64ControlFlowHypervisor {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        The rv64 package treats control-flow integrity and privilege entry as one subject. A syscall or user return is correct only when ordinary architectural state, floating-point and vector state, landing-pad state and shadow-stack state all agree. A hypervisor guest run is correct only when the supervisor-host state, guest status virtualization bit and exact trap result contract agree. Partial state is not a valid entry just because the program counter is right.
        """#)

        DocText("Landing pads").docHeading(1).tocID("landing-pads")

        DocText(#"""
        Zicfilp landing pads constrain indirect control flow. The architecture surface validates which entry points are indirect-branch targets and emits or checks the exact landing-pad sequence in the entry assembly. Supervisor CFI is not a best-effort hardening flag: entries that can be reached by architectural control transfer must be proven in the same evidence chain as the rest of the entry path. The control-flow QEMU probe executes legitimate targets and rejected transfers so the test distinguishes active enforcement from a CPU merely tolerating the instructions.
        """#)

        DocText("Shadow stacks").docHeading(1).tocID("shadow-stacks")

        DocText(#"""
        Zicfiss shadow-stack pages have a permission shape distinct from ordinary read/write memory. Encoding them as ordinary writable memory would destroy the protection being established. The package therefore exposes separate user and supervisor shadow-page leaf constructors and validates the initial shadow-stack pointer against the selected canonical translation mode. A malformed or noncanonical initial control stack is refused before entry rather than discovered as a later control-flow fault.
        """#)

        DocText(#"""
        User and supervisor control stacks are separate ownership domains. A user thread's initial control stack is built from the thread's user shadow mapping; the supervisor's stack is kernel state and never becomes user writable. Context switch owns the transition between these states together with integer, floating-point, vector and privilege state.
        """#)

        DocText("User entry and syscall return").docHeading(1).tocID("user-entry")

        DocText(#"""
        User threads begin in a defined clean state. Scalar floating-point and vector registers are zeroed and the corresponding sstatus state is Initial, so the first thread cannot observe leftovers from firmware, the kernel or another thread. RVV vector state is eager ordinary thread state under Tarwin's section 12.10 decision; a missing lazy-vector mechanism is not an rv64 gap because lazy vector operation is not the architecture contract.
        """#)

        DocText(#"""
        Syscall entry returns the full four-register architecture result contract. Truncating the upper result registers would silently change the ABI even when the first return register looks correct in simple tests. The QEMU syscall-entry probe covers the complete contract under Zicfilp and Zicfiss, which is exactly the combination where a partial implementation often appears to work until asynchronous control flow exercises the missing state.
        """#)

        DocText("Hypervisor admission").docHeading(1).tocID("hypervisor-admission")

        DocText(#"""
        The hypervisor boundary is evidence-first. Running a guest requires the ratified H extension, correctly constructed stage-one and stage-two translation context, exact guest state storage and hstatus evidence that the prior virtualization level is correct. The guest-run word count is fixed because the assembly contract returns not just a program counter but status, cause, trap value and instruction-transform evidence. A caller that supplies the wrong state shape or clears the required virtualization bit is refused before any guest instruction runs.
        """#)

        DocText(#"""
        The guest-entry probe executes real virtualization behavior under an emulator with the ratified extension. Linux QEMU version differences matter here: old versions expose only experimental hypervisor spelling, so absence of the ratified extension is missing harness evidence rather than proof that the kernel path failed. The conformance machinery preserves that distinction.
        """#)

        DocText("Stage two and invalidation").docHeading(1).tocID("stage-two")

        DocText(#"""
        Stage-two translation has different ownership from user stage-one translation. Guest physical addresses are not user virtual addresses, host physical backing is not guest-owned memory and invalidation operands differ. The architecture package keeps these types and operations distinct so a correct stage-one implementation cannot be accidentally reused where a guest walker would interpret different state.
        """#)

        DocText(#"""
        Stage-two invalidation is verified live because the important question is not whether an instruction encoding assembles; it is whether a subsequent guest walk observes the invalidation. Host tests cover portable operands and refusal boundaries, while the probe supplies real walker-order evidence.
        """#)

        DocText("Guest interrupt-file state").docHeading(1).tocID("guest-interrupt-file-state")

        DocText(#"""
        A RISC-V virtual interrupt controller is architectural state, not a device emulation convenience. The AIA IMSIC interrupt file consists of pending bits, enable bits, delivery control and the priority threshold. Identity zero is reserved, files end at a whole 64-identity bitmap word, and IMSIC identity numbers are also priority numbers. Tarwin models those facts directly in fixed maximum storage: posting coalesces repeated MSIs into one pending bit, selection scans at most thirty-two bitmap words, and claiming clears exactly the selected bit rather than consuming a queue entry.
        """#)

        DocText(#"""
        Snapshot and restore use one canonical 68-word representation. It records the implemented endpoint, exact zero-or-one delivery encoding, eleven-bit threshold and every pending and enable bitmap word, including zero proof for reserved and unimplemented bits. Validation is all-or-nothing: a malformed endpoint, control value or tail bit produces no file at all rather than a partially restored vCPU. Transport byte order, authentication, migration lifetime and device ownership remain composition responsibilities; this package guarantees only the architectural evidence being restored is complete and exact.
        """#)

        DocText(#"""
        The same model implements the rv64 indirect-register access rules used by VS-mode software. Bitmap accesses are even/odd register pairs, odd selectors are invalid, reserved identity zero is read-only zero and writes outside the configured end are ignored in exactly the way implemented hardware bits require. Host tests compare these operations against the architectural priority and TOPEI encodings so integration code can rely on behavior rather than duplicating bit-level IMSIC knowledge.
        """#)

        DocText("Boundary discipline").docHeading(1).tocID("boundary-discipline")

        DocText(#"""
        The architecture package stops at the hypervisor primitive boundary. vCPU scheduling, dirty logging policy, device assignment, clock scaling, cancellation and guest memory ownership belong to the hypervisor and virtual-machine composition. The rv64 package's responsibility is narrower and stronger: never enter a guest or user thread with malformed privilege, control-flow or translation state, and return exact evidence when control comes back.
        """#)
    }
}
