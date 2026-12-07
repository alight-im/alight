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

        DocText(#"""
        User-mode state isolation also includes the Smstateen/Ssstateen boundary. Every primary, secondary and suspend-resume hart entry writes `sstateen0...3` to zero and proves exact zero readback before user execution can be published. This is not an optimization for unused registers: those CSRs gate custom state, Zcmt `jvt` and future small extension state that has no `sstatus` XS field. A read-only one bit would mean user threads could exchange state the kernel neither contexts nor admits, so the hart is refused as bad boot evidence rather than booted with a covert channel.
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
        Stage-two construction now covers the architectural x4 root geometry, ordinary and large leaves, contiguous base and device ranges, Svnapot replication and detach, host-table aliasing refusal, dirty-tracking ownership and live-edit ordering. That construction still stops at unpublished memory. The hypervisor must allocate the VMID through the machine-wide ownership primitive, publish `hgatp` exactly, retire old roots only after walkers are quiescent and apply HFENCE.GVMA with operands interpreted in the selected x4 mode; HFENCE.VVMA remains a VS-stage operation keyed by the current VMID and guest ASID. Construction, register publication and invalidation are separate because each has a different ownership boundary.
        """#)

        DocText(#"""
        VMID ownership is now explicit architecture state rather than an informal allocator hidden in composition. Tarwin reserves VMID zero because the same value in HFENCE.GVMA's rs2 operand is the all-VMID wildcard, so giving zero to one guest would make single-owner retirement invalidation ambiguous. The HGATP constructor enforces the same boundary: zero is accepted only in the untranslated Bare control, while every translated x4 mode requires a nonzero implemented identifier. The machine-wide allocator covers the implemented one-to-fourteen-bit width in fixed bitmap storage, never allocates zero, keeps live and retiring epochs distinct and refuses further allocation when every implemented nonzero identifier is live or still being invalidated. Retirement begins by withdrawing the identifier from new use and capturing the composition's exact dense logical-hart roster for every hart that has published or may still cache the epoch. Each such hart owes the token's all-address HFENCE.GVMA; local or remote execution returns exact fence evidence and the token consumes one matching whole-VMID completion per pending hart. Evidence for another VMID, a single-page fence, a repeated hart or a hart outside the roster cannot advance retirement. Completion returns the identifier to the free population only when every required hart fence has been consumed, and duplicated retirement evidence cannot release one epoch twice because completion also validates the live retirement bit itself.
        """#)

        DocText(#"""
        A live-edit sequence is admitted only while the machine-wide allocator says its nonzero VMID is live, so a free, reserved or retiring namespace cannot acquire new mutation evidence. Live-edit invalidation is executable architecture evidence rather than a comment in the edit sequence. A scoped guest shootdown validates the nonzero VMID, x4 mode, nonzero aligned page or whole-address-space form as one value, derives the shifted HFENCE.GVMA operands for the selected Sv39x4, Sv48x4 or Sv57x4 mode and has distinct local and remote-call execution entry points. The remote-call form carries a pinned validated request to the target hart and returns the exact fence evidence; it does not reinterpret a mutable policy object after posting. This closes the gap between knowing that an edit needs invalidation and actually delivering the architected fence to the harts that may hold it. Whole-machine quiescence and waiting for every posted remote call remain composition responsibilities because only composition owns the hart roster, pinning lifetime and scheduler state.
        """#)

        DocText(#"""
        Stage-two invalidation is verified live because the important question is not whether an instruction encoding assembles; it is whether a subsequent guest walk observes the invalidation. Host tests cover portable operands, mode-width refusal boundaries, allocator exhaustion, retirement ordering, shootdown width and operand parity, and construction behavior, while the probe supplies real walker-order evidence.
        """#)

        DocText(#"""
        Production entry joins the two per-vCPU images instead of trusting their separate validation. Bare HGATP remains probe or diagnostic evidence, not production guest admission. An enterable state requires a translated nonzero VMID that the machine-wide allocator still owns, a guest-physical width representable in the selected x4 mode, identical `htimedelta` copies in the hypervisor-control and VS-system images, and counter-overflow delegation evidence that agrees between `hideleg` and the interrupt-image capabilities. This cross-state value is constructed under the same serialization as VMID lifetime and vCPU mutation; it closes the ambiguity that otherwise remains after each register bank has passed validation alone.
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
        Vector validation is architectural rather than byte-pattern filtering. Every f-register and vector-register bit pattern is legal data, including NaN payloads and agnostic lanes, so the format proof is exact size plus control-state consistency. `fcsr` and `vcsr` reject reserved control bits. `vtype` accepts either a valid SEW/LMUL/agnostic encoding or exactly the canonical `vill` illegal-setting form. Valid settings enforce the vector architecture's SEW less-than-or-equal LMUL-times-ELEN rule, compute VLMAX by exact power-of-two arithmetic, require `vl` not to exceed it and reserve every nonzero `vstart` outside it. Export and installation convert this image directly to and from the f/vector portion of a stopped vCPU's machine context: the architecture deliberately does not read the live hart's registers when answering for a stopped vCPU, because those registers belong to whichever thread is currently running. Integer, privilege, program-counter and shadow-stack fields remain outside the vector image and are preserved exactly during installation.
        """#)

        DocText("Hypervisor-control words").docHeading(1).tocID("hypervisor-control-words")

        DocText(#"""
        The guest-entry assembly cannot itself infer hypervisor control. Before control reaches it, the run path owes the hart exact `hstatus`, `hedeleg`, `hideleg`, `hie`, `hvip`, `hcounteren`, `henvcfg`, `hgeie`, `hgatp`, `htimedelta` and `hstateen0...3` state. Tarwin treats those fourteen words as one validated architectural image: malformed state is refused as a whole before publication, not CSR by CSR after a partially programmed guest has become observable. The image is not a machine-wide policy object; several fields are per-vCPU controls, while the machine capabilities that bound them remain hart-admission evidence.
        """#)

        DocText(#"""
        Validation is architectural rather than a bit-count check. `hgatp` admits only the ratified Bare, Sv39x4, Sv48x4 and capability-proven Sv39x4, Sv48x4 and Sv57x4 implementations, checks VMID evidence and requires the root PPN to correspond to a 16 KiB-aligned implemented physical address. Bare carries no hidden VMID or root. `hstatus` requires little-endian VS-mode, XLEN=64, implemented VGEIN evidence and zero WPRI fields while retaining GVA, SPV and SPVP as trap-transition state. `hedeleg` rejects causes that the privileged architecture owns for the host, and `hideleg` is confined to the portable virtual software, timer and external positions rather than implementation-defined platform causes. Shlcofideleg evidence independently admits the counter-overflow delegation bit instead of treating it as universally present or universally impossible.
        """#)

        DocText(#"""
        Environment configuration is capability-aware. Cache maintenance, landing-pad, shadow-stack, pointer-masking, Svpbmt and Sstc controls come from the mandatory rv64 closure; Svadu and double-trap evidence remain explicit optional inputs. Reserved CBIE and pointer-masking encodings are malformed even when all other bits are valid. `hideleg` bit thirteen is capability-gated Shlcofideleg evidence rather than assumed counter-overflow routing. `hie` retains only the portable virtual and implemented guest-external enable positions; `hvip` is the writable injection source, while read-only `hip` summary state is never mistaken for an input. Counter enables retain their architectural thirty-two-bit shape, and guest external enables cannot exceed GEILEN.
        """#)

        DocText(#"""
        State enables are the hypervisor half of the same covert-channel boundary. `hstateen0` validation admits only architectural control positions: custom state, the integer-register floating-point CSR case, Zcmt `jvt`, control-transfer records, debug-trigger context, IMSIC, the rest of AIA, indirect CSR access, environment configuration and the bit governing guest access to `sstateen0`. Machine-only SRMCFG and privileged-1.13 positions are WPRI in `hstateen0` and rejected, as is bit 61. `hstateen1...3` currently define only their bit-63 access controls. The architecture validates the shape but deliberately does not decide policy: a hypervisor may grant only state it contexts or virtualizes, and exact publication readback decides whether WARL hardware accepted that policy.
        """#)

        DocText(#"""
        Exact publication readback remains the composition's proof that implemented WARL hardware accepted the validated control, because this package never normalizes a dropped control into a new one. The architecture primitive publishes the image only after the value boundary has admitted it, writes `hgatp` last in the control sequence and executes full G-stage and VS-stage fences before returning: the transition can retire one VMID while activating another, and environment-control changes can alter interpretation of the active VMID's stage-one tables, so no single-address or single-VMID fence is honest evidence for it. Capture reads the same canonical fourteen words back. Exact publish/capture comparison is machine admission; hardware that drops a required control bit fails rather than silently running a weaker guest. The rv64 guest-entry probe now performs that production write/capture comparison on the emulator before it enters a guest: a hart without the required control or state-enable implementation is reported as missing execution evidence, while a successful run proves the CSR ordering, final `hgatp` publication and full fences beside the ordinary guest-entry contract. Non-retentive firmware idle saves and restores the same state-enable tuple with the rest of the hypervisor bank, so a wake cannot silently widen the guest boundary.
        """#)

        DocText("Boundary discipline").docHeading(1).tocID("boundary-discipline")

        DocText(#"""
        The architecture package stops at the hypervisor primitive boundary. vCPU scheduling, dirty logging policy, device assignment, clock scaling, cancellation and guest memory ownership belong to the hypervisor and virtual-machine composition. The rv64 package's responsibility is narrower and stronger: never enter a guest or user thread with malformed privilege, control-flow or translation state, and return exact evidence when control comes back.
        """#)
    }
}
