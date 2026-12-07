import DocKit

/// Conceptual guide to wait donation: how a thread that waits for another
/// lends it its scheduling class across every kind of blocking the kernel
/// knows, through one wait-propagation graph.
@DocPage(title: "Tarwin wait donation", path: "tarwin/syscall/wait-donation")
enum WaitDonationGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Priority inversion is not a mutex problem; it is a waiting problem. A thread blocked on a wait word, a kernel mutex, a port or a synchronous call is in each case lending its execution opportunity to whichever thread can end the wait. Tarwin therefore keeps one wait-propagation graph for the whole kernel rather than an inheritance mechanism per primitive. Every kind of wait shares the graph, so a chain may cross kinds: a thread blocked on a wait word whose owner is itself blocked on a kernel mutex raises the mutex holder, and a server answering a synchronous call inherits through the same edges as any lock owner.
        """#)

        DocText("What is lent").docHeading(1).tocID("what-is-lent")

        DocText(#"""
        What crosses an edge is the scheduling class, never a realtime reservation. Section 12.5 gives admitted realtime budget to the server of a synchronous call, not to an arbitrary lock owner: a reservation lent through an unspecified wait would let any thread that holds a contended word run on budget it was never admitted for. A deadline thread's waiters therefore lend and receive the interactive class, the highest a wait can give, because the scheduler's graph carries classes only. A thread that no longer exists is carried at the lowest class, so a chain passing through it still reaches the owners beyond; a dead thread must not sever a live donation, and it must not inherit anything either.
        """#)

        DocText(#"""
        The graph lends exactly while the wait lasts. When a wait ends — however it ends, whether by wake, cancellation, timeout or termination — the edge is removed and every thread down the chain returns to the strongest of its own class and whatever its remaining waiters still lend it. Inherited class is recomputed, not remembered: the scheduler is told the new effective class of each thread whose inheritance changed, and a thread with no lender left runs at its own class again.
        """#)

        DocText("Edges from machine evidence").docHeading(1).tocID("edges")

        DocText(#"""
        The wait tables already report every blocking-state transition to the kernel's machine layer as address changes: a block, a wake and a move of sleepers between words. Wait donation turns each into the graph's edge. A block with an owner begins one; a wake ends it; a move ends the edge to the owner of the word being left and begins one to the owner the target names. A wait with no owner — a 64-bit word, an object wait, a sleep — takes no lock of the join at all, because there is nobody to lend to. The thread a wait slot belongs to is kept beside the graph, written when the wait blocks under its bucket lock, because a wake or a move names a ticket and may be delivered on another thread entirely.
        """#)

        DocText(#"""
        Owners are named in the namespace of the priority-inheritance word's low 31 bits, the same namespace the wait tables use. The composition maps one such identifier to its run queue. Because owner names are machine evidence rather than object handles, no handle lifetime or object lock enters the donation path: the graph changes under one spin lock nested inside a wait table's bucket lock and outside the scheduler's, and the scheduler operations it invokes take only the scheduler's own locks, never sleeping and never re-entering a wait table.
        """#)

        DocText("Cost shape").docHeading(1).tocID("cost-shape")

        DocText(#"""
        A change costs the length of the chain it sits on plus the waiters that reach that chain — never the number of threads in the system and never the number of unrelated waits. The graph itself is fixed storage: one edge per thread that can wait, with power-of-two waiter and owner indexes sized at creation. A correctly sized graph cannot fill, because a thread holds at most one wait at a time. Construction fails rather than running with donation silently off: a kernel that cannot index its edges has no weaker inheritance mode to fall back to, because unnoticed inversion is worse than a boot that refuses to proceed.
        """#)

        DocText(#"""
        Class changes follow the same graph. When a thread's own class changes — a quality-of-service update, a job ceiling — what it lends while it waits and what it is lent are both recomputed along the chains it participates in. The call is made after the scheduler holds the new class, so the recomputation reads a single coherent class rather than racing the update.
        """#)

        DocText("Composition boundary").docHeading(1).tocID("composition")

        DocText(#"""
        The package is deliberately neither the scheduler nor a wait primitive: it sits between them, because neither side may depend on the other. The scheduler supplies each thread's own class and accepts the lent-class notifications; the wait tables supply the blocking transitions. What remains for a kernel composition is wiring: pin the storage, size the edges to the thread count, route the machine layer's scheduling evidence through it and answer the scheduler protocol with the real run queues. A composition that skips the join does not have weaker donation semantics — it has unbounded priority inversion on every kernel mutex, port and synchronous call, because no fallback inheritance exists anywhere else in the design.
        """#)
    }
}
