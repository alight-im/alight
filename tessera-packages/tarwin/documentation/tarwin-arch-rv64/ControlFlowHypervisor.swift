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

        DocText("Guest system and vector state").docHeading(1).tocID("guest-system-vector-state")

        DocText(#"""
        A stopped rv64 vCPU has more architectural state than its integer registers and program counter. The package now represents the per-vCPU VS-mode control state as a fixed sixteen-word architecture format: `vsstatus`, `vsie`, `vstvec`, `vsscratch`, `vsepc`, `vscause`, `vstval`, `vsip`, `vsatp`, `vstimecmp`, `htimedelta` and five zero-reserved growth words. This is deliberately not a dump of hypervisor policy. `hstatus`, delegation, `hgatp`, environment configuration and interrupt-file ownership stay with machine composition, while the VS image is the per-vCPU state migration must preserve underneath that policy.
        """#)

        DocText(#"""
        Validation is capability-driven and fail-closed. `vsstatus` must carry the mandatory 64-bit UXL form, zero WPRI fields, zero unsupported big-endian/custom-extension/double-trap state, and an SD bit that agrees with the FS/VS dirty summary hardware would expose. VS interrupt images admit only the defined virtual software, timer, external and delegated counter-overflow positions. `vstvec` rejects reserved modes, `vsepc` rejects the impossible low bit, and `vsatp` is checked against the machine's implemented ASID width, guest-physical width and optional Sv57 evidence. `vsscratch`, `vscause` and `vstval` remain exact WARL/WLRL state because no portable reserved bits exist in their 64-bit images; inventing field restrictions there would make snapshots less faithful, not safer.
        """#)

        DocText(#"""
        Scalar floating-point and RVV state share a separate self-describing image because their ownership and sizing rules differ from control registers. The image carries f0 through f31, `fcsr`, `vtype`, `vl`, `vstart`, `vcsr`, embedded `vlenb` evidence and exactly thirty-two vector registers for the machine's uniform width. There is no maximum fixed buffer pretending every hart has the same VLEN: the byte count is a pure function of admitted machine evidence, and migration refuses a target whose uniform `vlenb` differs.
        """#)

        DocText(#"""
        Vector validation is architectural rather than byte-pattern filtering. Every f-register and vector-register bit pattern is legal data, including NaN payloads and agnostic lanes, so the format proof is exact size plus control-state consistency. `fcsr` and `vcsr` reject reserved control bits. `vtype` accepts either a valid SEW/LMUL/agnostic encoding or exactly the canonical `vill` illegal-setting form. Valid settings enforce the vector architecture's SEW less-than-or-equal LMUL-times-ELEN rule, compute VLMAX by exact power-of-two arithmetic, require `vl` not to exceed it and reserve every nonzero `vstart` outside it. This gives the future register-set implementation a state boundary that cannot silently normalize a vCPU into a different vector machine.
        """#)

        DocText("Hypervisor-control words").docHeading(1).tocID("hypervisor-control-words")

        DocText(#"""
        The guest-entry assembly cannot itself infer hypervisor control. Before control reaches it, the run path owes the hart exact `hstatus`, `hedeleg`, `hideleg`, `hie`, `hvip`, `hcounteren`, `henvcfg`, `hgeie`, `hgatp` and `htimedelta` state. Tarwin treats those words as one validated architectural image: malformed state is refused as a whole before publication, not CSR by CSR after a partially programmed guest has become observable. The image is not a machine-wide policy object; several fields are per-vCPU controls, while the machine capabilities that bound them remain hart-admission evidence.
        """#)

        DocText(#"""
        Validation is architectural rather than a bit-count check. `hgatp` admits only the ratified Bare, Sv39x4, Sv48x4 and capability-proven Sv57x4 modes, checks VMID evidence and requires the root PPN to correspond to an aligned implemented physical address. Bare carries no hidden VMID or root. `hstatus` requires little-endian VS-mode, XLEN=64, implemented VGEIN evidence and zero WPRI fields while retaining GVA, SPV and SPVP as trap-transition state. `hedeleg` rejects causes that the privileged architecture owns for the host, and `hideleg` is confined to the portable virtual software, timer and external positions rather than implementation-defined platform causes. Shlcofideleg evidence independently admits the counter-overflow delegation bit instead of treating it as universally present or universally impossible.
        """#)

        DocText(#"""
        Environment configuration is capability-aware. Cache maintenance, landing-pad, shadow-stack, pointer-masking, Svpbmt and Sstc controls come from the mandatory rv64 closure; Svadu and double-trap evidence remain explicit optional inputs. Reserved CBIE and pointer-masking encodings are malformed even when all other bits are valid. `hideleg` bit thirteen is capability-gated Shlcofideleg evidence rather than assumed counter-overflow routing. `hie` retains only the portable virtual and implemented guest-external enable positions; `hvip` is the writable injection source, while read-only `hip` summary state is never mistaken for an input. Counter enables retain their architectural thirty-two-bit shape, and guest external enables cannot exceed GEILEN. Exact publication readback remains the composition's proof that implemented WARL hardware accepted the validated control, because this package never normalizes a dropped control into a new one. The architecture primitive publishes the image only after the value boundary has admitted it, writes `hgatp` last in the control sequence and executes a full G-stage fence before returning: the transition can retire one VMID while activating another, so no single-address or single-VMID fence is honest evidence for it. Capture reads the same canonical ten words back. Exact publish/capture comparison is machine admission; hardware that drops a required control bit fails rather than silently running a weaker guest.
        """#)

        DocText("Boundary discipline").docHeading(1).tocID("boundary-discipline")

        DocText(#"""
        The architecture package stops at the hypervisor primitive boundary. vCPU scheduling, dirty logging policy, device assignment, clock scaling, cancellation and guest memory ownership belong to the hypervisor and virtual-machine composition. The rv64 package's responsibility is narrower and stronger: never enter a guest or user thread with malformed privilege, control-flow or translation state, and return exact evidence when control comes back.
        """#)
    }
}
