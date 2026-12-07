import DocKit

/// Conceptual documentation for exact thread resource teardown and the
/// user-memory retention rule of noncooperative thread death.
@DocPage(title: "Thread resource teardown", path: "tarwin/task/thread-resource-teardown")
enum ThreadResourceReclaimGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Ending a thread and reclaiming everything that mentions it are different events. Execution death is a first-claimant state-machine edge; teardown is a bounded worker drain that can lag because a memory object, scheduler registration or machine resource is not yet ready. Tarwin must not turn that delay into either duplicate release or premature reuse. `ProcessThreadRegistry` therefore carries exact per-generation resource progress in the same fixed slot that carries execution lifetime, and `drainEndedResources` composes the machine owner's commit closures with the registry's exact end cause.
        """#)

        DocText("Two resource families").docHeading(1).tocID("two-resource-families")

        DocText(#"""
        Kernel execution resources always die with the thread. The kernel stack, user shadow stack, machine context and scheduler registration are not user memory a runtime may reuse, so they are committed exactly once before retirement. The user stack and thread-control storage follow the ownership rule in LibTessera: a cooperative `Thread.exit` can return them to the runtime, but `Thread.kill` terminates without unwinding and its stack is leaked until process exit. That “leak” is deliberate ownership transfer to process teardown, not an unaccounted kernel leak. The same retention applies to a thread killed before start, a thread terminated directly at its synchronous exception boundary and a thread condemned by process termination: none of those deaths ran the user unwinding that would make individual stack reclamation safe.
        """#)

        DocText(#"""
        Creation rollback is different again. A thread discarded before publication was never observable as a user thread. If the fused spawn machine had already reserved its user stack and control storage, rollback can reclaim those resources immediately because no user runtime could have taken ownership. `ThreadUserResourceReclaimDisposition` makes those three cases — runtime-reclaimable, creation-rollback-reclaimable and retained-until-process-teardown — a function of the exact end cause rather than a teardown-worker's guess.
        """#)

        DocText("Exact partial progress").docHeading(1).tocID("exact-partial-progress")

        DocText(#"""
        A resource release closure is an atomic commit edge. Returning false means nothing committed and the whole class remains owed; returning true means the whole class committed. The registry records kernel-resource and user-resource completion separately before it retires the slot. If kernel teardown commits but user-memory teardown refuses, a later drain skips the kernel closure and retries only the user edge. This removes the impossible choice a monolithic closure would have after partial success: repeating an already released kernel stack or retiring while user memory ownership is unresolved.
        """#)

        DocText(#"""
        Refusal is bounded rather than fatal. As with ordinary retirement, an incomplete slot rotates behind the ended FIFO so one unready memory object cannot starve unrelated threads. Each serialized pass attempts a resident generation at most once, retirement remains generationed, and a recycled slot starts with clean resource-progress bits. The worker-visible `ThreadResourceTeardownDrain` counts attempted, retired, committed and deliberately retained generations as evidence; those counters do not feed back into authority.
        """#)

        DocText("Ownership boundary").docHeading(1).tocID("ownership-boundary")

        DocText(#"""
        The registry does not unmap memory. It sequences ownership and proves exactness; the memory and machine packages perform the operations. For a retained killed-thread stack, no per-thread unmap exists at all: the process memory-release step destroys the whole address space and its accounting in the ordered termination composition. Runtime-owned stacks created outside fused spawn can answer the user-release edge as their owner requires, but the registry still enforces the noncooperative-death rule before execution-slot retirement. Host tests prove cooperative reclamation order, every noncooperative retention case, creation rollback, retry without repeated commit, FIFO fairness under refusal and cost at a thousand-ended-thread scale. They do not prove the memory package's unmap implementation or a booted process teardown; those remain with their owning packages.
        """#)
    }
}
