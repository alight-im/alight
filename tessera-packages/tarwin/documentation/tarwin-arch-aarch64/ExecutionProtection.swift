import DocKit

/// Conceptual guide to aarch64 execution state and hardware-backed protection.
@DocPage(title: "aarch64 execution protection", path: "tarwin/arch-aarch64/execution-protection")
enum TarwinAarch64ExecutionProtectionGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        The aarch64 execution boundary is the composition of exact register state and several independent hardware protections. Tarwin does not treat control-flow integrity, memory tagging, speculation control or lazy vector state as optional decorations added after a context switch works. Each has architectural state that must be preserved, admitted and enabled in the right order, and each failure mode is fail-closed because a missing bit can silently turn a proved boundary into ordinary executable memory or unprotected control flow.
        """#)

        DocText("Machine contexts and trap frames").docHeading(1).tocID("contexts-trap-frames")

        DocText(#"""
        A machine context is the architectural state needed to resume kernel execution: callee-owned integer registers, kernel stack state, floating-point control and the complete ordinary vector register bank. It is a fixed serialization shared with assembly, not a Swift struct whose layout may be reinterpreted. A trap frame is the exact interrupted user or kernel state delivered by exception entry. The dispatcher's view is deliberately narrow: only the result registers needed by the call contract may be mutated, while the rest of the interrupted state is preserved as evidence.
        """#)

        DocText(#"""
        Exception syndromes preserve the raw EC, IL, ISS and ISS2 encoding and decode named fields without collapsing unknown classes into a catch-all. Future or implementation-defined exception evidence must remain visible to diagnostics and policy; refusing or reinterpreting it as an ordinary fault would corrupt the memory and security decisions made above the architecture layer.
        """#)

        DocText("Stacks and per-CPU control").docHeading(1).tocID("stacks-percpu")

        DocText(#"""
        Kernel thread stacks and exception stacks are validated by topology, not merely by size. A valid stack has the architectural usable extent, an unmapped guard immediately below it, writable backing at the corresponding physical pages and no overlap with its shadow or control storage. TPIDR_EL1 names the per-CPU control block whose first words are owned by entry assembly. Control initialization establishes the exception-stack top, zero nesting, publication gates and thread-work state before vectors can use them.
        """#)

        DocText(#"""
        Exception entry runs on the per-CPU exception stack. Work that can sleep or switch threads is deferred to the interrupted thread's kernel stack through the thread-work publication mechanism. This preserves a small, exact exception environment while preventing scheduler or memory work from consuming the emergency stack.
        """#)

        DocText("Pointer authentication and branch targets").docHeading(1).tocID("pac-bti")

        DocText(#"""
        Kernel pointer-authentication keys are one machine-wide per-boot set derived from the authenticated boot entropy seed before other CPUs are released. Derivation is domain-separated by key and word index, and an all-zero result is never accepted as key material. The enable sequence turns on the architectural instruction and data key controls plus branch-target identification without enabling compatibility holes that Tarwin kernel text does not need.
        """#)

        DocText(#"""
        The assembly uses authenticated return forms where the architecture requires them and keeps landing pads at exported primitive entries. The exact placement is checked by assembly-audit probes because a missing landing pad or an authentication failure is not observable as a ordinary host-test failure.
        """#)

        DocText("Guarded control stacks").docHeading(1).tocID("guarded-control-stacks")

        DocText(#"""
        FEAT_GCS backward-edge protection has distinct user, kernel-thread and exception-stack state. User GCSPR_EL0 is part of trap and first-entry state only under the machine-wide feature gate; the kernel's current or initial EL2 guarded-stack pointer is part of machine context. First-entry shadow storage is initialized while it is still ordinary writable memory and only then published with its guarded treatment, avoiding a privileged write around the protection being established.
        """#)

        DocText(#"""
        Migration between non-GCS and GCS execution forms executes the architected synchronization barrier at the boundary. A zero user guarded-stack pointer on a lower-exception-level return is fatal composition state rather than an implicit decision to run user code without the protection the machine admitted.
        """#)

        DocText("Speculation boundaries").docHeading(1).tocID("speculation")

        DocText(#"""
        Speculation control is model evidence plus architectural feature evidence. CSV2 and CSV3 determine whether cross-context branch-target and speculative-fault behavior can satisfy Tarwin's baseline. FEAT_CLRBHB, FEAT_ECBHB, the train-versioned CPU-model table and firmware workaround evidence select the entry mitigation in that order. A CPU with unknown exposure is unsupported; Tarwin does not run a weaker boundary and call it best effort.
        """#)

        DocText(#"""
        Process-boundary context switches use the barrier form when job identity differs or is unknown. Guest entry and exit use the same evidence-driven overwrite, with the control copied before guest-controlled register state can affect what the host trusts. The overwrite is placed before host state is reloaded so predictor work is not itself ordered after observable host execution.
        """#)

        DocText("Native probe recovery").docHeading(1).tocID("native-probe-recovery")

        DocText(#"""
        Native probes enter through the same exception machinery as every other kernel trap, but they are neither kernel text nor ordinary userspace faults. The architecture port therefore carries two narrow facts and no probe policy: the dense logical processor number assigned by boot composition, and the CPU-local publication of a contiguous table of helper-frame slots. Hardware MPIDR affinity is never an index into that table. Slot-table validation proves kernel-range membership for the exact 48-bit or 52-bit translation regime, pointer alignment, bounded logical-processor coverage and overflow-free indexing before one per-CPU control word is published.
        """#)

        DocText(#"""
        A trap in the current probe image becomes recoverable only after the probe dispatcher has proved ownership. The architecture classifier then gives native-probe recovery precedence over user-copy fixup and panic classification because the faulting program counter belongs to the hit rather than to kernel implementation. Recovery mutation is deliberately exact: ELR receives the validated aligned kernel recovery pad and x0 receives the trampoline state, while every other interrupted register, stack, syndrome and control-flow word remains evidence of the original trap except the pending BTYPE expectation, which is cleared because the recovery pad is not the interrupted indirect branch's dynamic destination. Whether the pad carries the required BTI landing instruction is composition proof; the frame itself cannot inspect instruction bytes.
        """#)

        DocText(#"""
        Publication and withdrawal are CPU-local and ordered around the precomputed slot word. The shape of the table appears before the hot slot address during publication, and the slot disappears before stale shape words during withdrawal. This is not a live reconfiguration protocol: boot installs the table before hooks are armed, and teardown withdraws it only after probe entry has been unpublished and drained. The hot helper lookup consequently reads one word and never locks, scans or depends upward on the probe package.
        """#)

        DocText("Vector and floating-point state").docHeading(1).tocID("vector-state")

        DocText(#"""
        Ordinary floating-point and vector state is eager in machine context because the scheduler's kernel-floating-point bracket needs standalone save and restore primitives independent of a thread context. SVE and SME state are scalable: vector lengths are exact quadwords-minus-one architectural values, storage layout depends on the selected length, and first-use lazy access is controlled through the dependent CPACR fields. A malformed length is never rounded to a supported size.
        """#)

        DocText("User copies").docHeading(1).tocID("user-copies")

        DocText(#"""
        Bulk user copies use unprivileged load and store instructions for every user-side byte. Width, alignment and fixup labels are architecture contract, and the copy-fault decoder consumes the exact access slot rather than guessing from the faulting program counter shape. This keeps a user-memory failure resumable or reportable without turning it into a kernel memory corruption.
        """#)
    }
}
