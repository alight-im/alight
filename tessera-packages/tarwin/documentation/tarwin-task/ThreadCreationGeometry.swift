import DocKit

/// Conceptual documentation for the thread creation geometry, spawn resource
/// layout, first-entry validation and machine-context restore composition in
/// `TarwinTaskCore`.
@DocPage(title: "Thread creation geometry and machine context", path: "tarwin/task/thread-creation-geometry")
enum ThreadCreationGeometryGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin has no thread entry point that begins as trusted execution. A thread is created suspended from user-supplied geometry — an entry, an argument, a stack pointer and a thread-control-block address — and the kernel must prove every part of that geometry before the first machine frame can exist. `TarwinTaskCore` separates that proof into three layers with distinct owners: `ThreadCreateContract` validates the exact architectural shape of one thread, `ThreadSpawnLayout` turns the fused spawn call's sizes into the guarded mapping shape the address-space owner must reserve, and `MachineContextRestoreContract` proves which process and thread state a dispatch must install. None of them allocates memory or trusts a user address.
        """#)

        DocText("The creation contract").docHeading(1).tocID("the-creation-contract")

        DocText(#"""
        `ThreadCreateContract` is the architectural invariant list of section 11.3 rules 1, 2 and 4 made exact. The user stack is page-aligned with a guard region of at least 64 KiB below it; the requested guard is a floor, not a negotiation, because stack overflow must fault before it can write another mapping. The user shadow stack is exactly one eighth of the user stack, rounded up to at least 16 KiB and then to page granularity, guarded on both sides and private to the thread. Kernel stack and kernel shadow-stack sizes are architectural constants of the contract rather than user input. The initial stack pointer must already satisfy the ISA's alignment rule — including x64's odd eight-byte return-address displacement — and must name a byte inside the proven user stack. The thread-control-block address is nonzero and 64-byte aligned so the thread-pointer register can be installed at creation and preserved per thread across every later switch. It must also name memory outside both the user stack and its contiguous guard: the control block is control data, not stack contents, and placing it in either range would let overflow or a guard fault destroy the architectural thread pointer before the fault owner can reason about it. The end of the user stack remains valid because the stack range is exclusive and the fused spawn layout places control storage immediately after it.
        """#)

        DocText(#"""
        Creation is deliberately not executable authority. A new contract is in the suspended phase, and the only mutation the type itself offers is the one-way `start` edge. Everything else — admission into the execution registry, machine-restore composition, kill and exit — lives in the registry and lifecycle owners, because suspended creation geometry that never composes into a valid restore must never become a thread that ran.

        Geometry validation is not memory ownership. `ProcessExecutionLifecycle.admitThreadWithMemoryOwnership` and `spawnThreadWithMemoryOwnership` are the user-memory-backed creation edges: before job width, process membership, object publication or a machine frame is consumed, the memory owner must prove that the exact guarded user-stack extent is a valid writable Memory mapping and that the exact thread-control byte is in writable control storage. Missing ownership is `.unownedMemory` and needs no rollback because nothing has been consumed. The unproven lower-level entries remain for the fused kernel-created reservation and machine compositions that established the same proof before entering lifecycle; they are not a license for user-supplied addresses. `admitThreadWithFreezeAndMemoryOwnership` is the same edge when freeze registration is also creation membership: memory ownership is proved before either freeze or execution state is consumed.
        """#)

        DocText("Spawn layout as sizes, not mappings").docHeading(1).tocID("spawn-layout-as-sizes-not-mappings")

        DocText(#"""
        The fused `Thread.spawn` call supplies sizes rather than already-made mappings: a user passing mapping addresses would force the kernel to revalidate address-space ownership it is about to create anyway. `ThreadSpawnLayout` derives the complete resource list — user guard, user stack, one page of thread-control storage, user shadow stack, kernel stack and kernel shadow stack — with every size rounded to the ISA's page and the guard raised to the architectural floor. Zero sizes are absent resources rather than requests for kernel-invented defaults. The layout is the exact input the address-space owner reserves before the machine frame can be made; nothing in it scans or depends on the population of threads already alive.
        """#)

        DocText("First-entry validation").docHeading(1).tocID("first-entry-validation")

        DocText(#"""
        The first user instruction a thread executes is validated before entry rather than trusted from the image. `FirstEntryValidation` checks that the bytes at the entry carry the ISA-specific landing encoding: on aarch64 the `bti c` landing pad after the validation tag, on x64 the `endbr64` after the tag loaded by the preceding instruction, and on rv64 the landing pad whose label matches the tag. The frame constructors then prove the complete initial register state — entry alignment, nonzero bootstrap channel argument, stack alignment, thread-control-block alignment and the shadow-stack activation matching the process's immutable configuration. x64 and rv64 fail closed when their mandatory control-flow mechanisms are inactive; aarch64's guarded control stack is active exactly when machine evidence proved FEAT_GCS exists at launch. General-purpose registers other than the argument are zero and floating-point and vector state starts zeroed, so no kernel or parent state can leak into a new thread's first frame.
        """#)

        DocText("Machine-context restore composition").docHeading(1).tocID("machine-context-restore-composition")

        DocText(#"""
        Dispatch is a proof, not a copy. `MachineContextRestoreContract` composes the immutable process launch contract, the thread creation geometry, the current runtime state and the target CPU's ISA-feature evidence into one value. Construction refuses an ISA mismatch, refuses a CPU missing any feature bit required by the process's signed images, and initially refuses a thread-pointer mismatch, so a thread can never be restored with lazy vector state or execution prerequisites belonging to another machine context. The contract carries process-owned access-control state — identity, pointer-authentication keys, memory-tagging mode, `vscale`, shadow-stack configuration and system-call range — separately from the per-thread state: the user shadow-stack proof, kernel shadow-stack size, current thread pointer and the exact lazy save mask of extended units this thread has actually used.
        """#)

        DocText(#"""
        `processInstall` decides whether a restore must reinstall process state. A switch between threads of one process retains that state because keys, tagging and control-flow configuration are process-wide; a switch to another process reinstalls. The same process identity presenting different process-owned values is corruption and fails closed rather than restoring a mixture, because the launch contract is immutable and two differing copies cannot both be the truth. This is the exact boundary that keeps per-CPU installed state honest without paying a reinstall on every same-process switch.

The architectural thread pointer is per-thread runtime state rather than immutable creation geometry forever. `Thread.setTlsBase` enters the execution registry as an exact-generation replacement of a running, unblocked thread. The registry proves the new control-block byte is nonzero, aligned and outside the thread's own stack and guard, and the memory owner proves the whole replacement control-block extent is valid writable user memory before mutation. A blocked, suspended, stopping, ended or stale generation leaves the old value intact. Once that controlled edge has happened, the current runtime value is authoritative for `Thread.info` and every later restore; the immutable creation contract remains the initial geometry and the proof that the first runtime state was the one supplied at creation.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        Host tests prove the geometry contract's behavioral edges: guard-floor enforcement, shadow-stack sizing at page granularity, per-ISA stack-pointer alignment including the x64 displacement, nonzero non-overlapping thread-control-block geometry, controlled runtime replacement and ownership refusal, suspended-phase creation, spawn layout rounding, first-entry tag validation per ISA, CPU-feature placement refusal and restore composition refusal on ISA or unreplaced thread-pointer mismatch. They do not by themselves prove a booted CPU taking the first user instruction, the architecture frame layouts these contracts feed or the loader composition that supplies the executable bytes. Those edges are owned by the architecture packages and the syscall composition that consume this contract.
        """#)
    }
}
