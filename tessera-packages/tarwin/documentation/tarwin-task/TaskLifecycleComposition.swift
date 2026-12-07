import DocKit

/// Conceptual documentation for the embedded kernel lifecycle composition in
/// `TarwinTaskLifecycle`: the fixed process registry, its level-state worker,
/// footprint enforcement and exactly-once teardown publication.
@DocPage(title: "Task lifecycle composition", path: "tarwin/task/task-lifecycle-composition")
enum TaskLifecycleCompositionGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        `TarwinTaskLifecycle` is the kernel-side bridge of Tarwin section 11. The object system owns the job tree and cannot know memory management; the memory manager owns address spaces and cannot know jobs; the scheduler and I/O owners need per-process policy they can read without walking either. `TaskLifecycleRegistry` is the one composition point that joins them: it turns a process standing into the memory-pressure victim index and the first-in-line reclamation mark, turns footprint reports into job accounting or jetsam death, and turns termination into exactly-one address-space release, pressure retirement and policy removal. The whole composition is freestanding Embedded Swift over caller-pinned fixed storage, so it enters the kernel image with no allocation and no cost that grows with unrelated system population.
        """#)

        DocText("Fixed records and exact generations").docHeading(1).tocID("fixed-records-and-exact-generations")

        DocText(#"""
        Every admitted process occupies one fixed `LifecycleProcessRecord` in caller-pinned storage for the whole of its life. Three intrusive indexes make every hot operation population-independent: a koid tree resolves the process the kernel is acting on, an address-space tree resolves the generationed map name tarwin-mm uses in footprint reports, and a memory-slot tree resolves teardown completions. A free chain allocates slots in constant time. Lookup, admission, reporting and teardown never scan the table's capacity, so their cost is independent of how many other processes exist or have existed.
        """#)

        DocText(#"""
        A record is never trusted by slot alone. Every operation revalidates a generationed token, and recycling increments the slot's generation, so deferred work carrying an older token cannot mutate the next occupant. When a generation would wrap, the slot is retired rather than reused: a lifecycle token is exact object identity, and no wrap may ever validate a stale token against a later process. Process koids themselves are never reused, which is what makes death publication exact without tombstones.
        """#)

        DocText("Admission is a charged, atomic creation edge").docHeading(1).tocID("admission-is-a-charged-atomic-creation-edge")

        DocText(#"""
        `admitCreated` runs after the task space has created the process object and before any handle or first thread can escape it. Because image loading happened before the process existed, the initial memory term is read directly from the memory manager at this edge; every later change arrives as a footprint report naming the live record. The composed footprint is never only tarwin-mm bytes: it adds the process-registration fixed kernel storage, the victim and projection capacity reserved for the process and the image's exact preallocated thread-slot and handle-cell backing, all saturated at the representable ceiling rather than wrapping. Section 13.13 counts kernel memory held on a process's behalf against its job ceiling, so a full lifecycle admission is accountable before any publication can escape.
        """#)

        DocText(#"""
        The initial charge enters job accounting before the record goes live, and failure rolls the image and registration terms back while keeping the immutable backing charge that only teardown may reverse. A repeated admission cannot resize the live process's charge: the koid index is consulted first, so the duplicate edge is observed before any accounting mutation. Pressure admission happens before the record becomes live, and a process created into a frozen job has its existing image pages marked first in line for reclamation in the same edge; any failure unwinds the partial reservation without caller-visible state.
        """#)

        DocText("Standing is level state, never an event").docHeading(1).tocID("standing-is-level-state-never-an-event")

        DocText(#"""
        A job freeze, thaw, policy tightening or kill does not produce a message that can be lost. The task space's any-context kick path only sets one queued bit per process record and links the record into an intrusive FIFO; the work collapses any number of kicks because the worker rereads the current standing when it runs. The kick path takes only the registry spin lock, allocates nothing and costs one koid-index lookup, so it is safe from interrupt and call context. FIFO order matters: a kick rearmed by the very work the worker is applying cannot pass processes that were already waiting when the bounded pass began.
        """#)

        DocText(#"""
        Application is serialized through one publication turn. Inside it the worker rereads the standing from the task space rather than trusting any snapshot the kicker happened to take, so a worker whose kick was ordered before a job mutation either publishes first or rereads the mutated standing after it; it can never publish the older value behind the newer one. The same turn serializes the memory-pressure band and the frozen-memory reclamation mark together, because both are downstream of one level-state edge and two processors must never publish them in opposite orders. Deferred access to the process object runs inside the object space's read epoch, so termination cannot recycle the fixed process slot between queue pop and standing lookup.
        """#)

        DocText(#"""
        Creation is itself a standing edge: scheduler and I/O consumers receive the admitted process's initial projection even if its job never changes again. The scheduler/I/O projection carries CPU share, QoS ceiling, I/O rank, the inherited realtime reservation cap, the frozen bit and the explicit terminating bit. Terminal standing is published before the death claimant runs because teardown can release the process object's kernel reference synchronously, and consumers must not mistake the bounded interval before removal for an ordinary runnable process. A removal cannot fail because the projection is level state keyed by a never-reused koid.
        """#)

        DocText("Terminal standing is a death claimant").docHeading(1).tocID("terminal-standing-is-a-death-claimant")

        DocText(#"""
        `Job.kill` itself only changes the tree and kicks members; attributing death inside the any-context kick would take the task and job locks in the wrong nesting. The single bounded lifecycle worker is the serialization point: when a drained standing reads as terminal, the worker asks the task space to terminate the still-live generation as `.jobKilled`. The task space's first-cause rule decides whether that claimant wins, so a concurrent exit, direct kill, crash or jetsam that already published keeps its attribution and the job kill is simply refused. The attribution attempt runs inside one object-space read epoch, so a concurrent exit can retire the fixed slot but cannot recycle it beneath the attempt.
        """#)

        DocText("Footprint enforcement ends in exact jetsam").docHeading(1).tocID("footprint-enforcement-ends-in-exact-jetsam")

        DocText(#"""
        Footprint reports are level state keyed by the generationed address-space name, resolved through the address index rather than a process scan. Every report republishes the composed total to pressure victim selection and to job accounting in the same edge, inside the object read epoch, so the charge either hits the exact live process or misses it and can never charge a recycled slot's next occupant. A job memory ceiling that refuses the growth does not drop the charge silently: pressure still receives the true footprint so victim selection stays accurate, while exactly one intrusive violation entry per record queues the enforcement work.
        """#)

        DocText(#"""
        The violation drain first retries accounting for the process's current footprint, because the refusal may already be resolved by the footprint shrinking or by another process leaving the job. Only if the exact current footprint still cannot enter job accounting does the worker terminate the process as a footprint-limit jetsam. Publication ordering closes the race honestly: each footprint mutation carries a publication sequence, and an accounting edge that raced a newer memory or external publication is requeued as the newest level state. Neither an accepted stale charge nor a stale refusal may decide a death. The queued entry carries the generation, so a stale violation can never condemn the next occupant of a recycled slot, and requeued work cannot pass violations already waiting when the bounded pass began.
        """#)

        DocText("Termination is an exactly-once publication chain").docHeading(1).tocID("termination-is-an-exactly-once-publication-chain")

        DocText(#"""
        Accepting retirement links the process record into a FIFO death-publication chain, and the record cannot recycle until that publication drains even after pressure retirement and memory teardown finish. This is not optional ordering hygiene: removing scheduler/I/O policy in the termination callback could be overtaken by a standing application that had already validated the live token, while removing it only in the bounded worker after that worker's in-flight application closes the race without sleeping in the any-context termination path. Popping unlinks the chain node but keeps its publication bit until the consumer returns, so memory or pressure completion cannot recycle the slot underneath an in-flight removal. The fixed slot itself is the death notice's ownership storage, so the chain needs no allocation and no recycled process can inherit or lose the notice.
        """#)

        DocText(#"""
        Termination effects compose in exact halves. `terminated` queues memory teardown once and retires lifecycle membership once, after the task layer has closed handles, notified observers and updated job accounting. Pressure retirement is separate from record state because memory teardown can finish while the pressure token is being retired on another processor. A release edge that the memory manager refuses before queueing is not dropped: exactly one retry entry per generation asks the bounded worker to try the current edge again, and a genuinely pending retry pins the record through its map ownership. A teardown that was never queued is pending work, never completed teardown. Completion arrives through `addressSpaceReleased` keyed by the memory-manager slot in logarithmic time, and the record recycles only when retirement, pressure and publication have all finished.
        """#)

        DocText(#"""
        A jetsam host never spins or scans: retirements and teardown completions bump one generation word, and `waitForRetirement` and `waitForMemoryTeardown` sleep on that word with the read ordered before the condition, so a completion between the two makes the wait word stale and cannot be slept through. Because the retired record stays alive until the memory manager's completion clears ownership, the host can prove the memory is gone rather than merely queued.
        """#)

        DocText("The bounded worker round").docHeading(1).tocID("the-bounded-worker-round")

        DocText(#"""
        Interrupts and call paths only enqueue; one sleepable worker drains. Every drain pass is explicitly bounded so the worker can run beneath a memory or scheduling deadline and cannot be captured by a continually refilled queue: unpopped work remains queued and nothing is lost. The round's order is deliberate. Standing applications run first because they are ordinary level state; terminal attribution is accepted inside the same drain. Death publications drain after the standing work of the round, so removal cannot overtake an application the worker had already begun. Footprint-violation enforcement and memory-release retries run in the same round, and retired-but-untorndown generations count as remaining work even when their release entered the memory manager successfully, because the worker may not report idle while a dead generation still owns its address space.
        """#)

        DocText("Scale boundary").docHeading(1).tocID("scale-boundary")

        DocText(#"""
        Every operation's cost is attached to the work it genuinely owes. Index operations are logarithmic in live population; drains are proportional to the entries they actually pop; queueing is constant-time; recycling is constant-time. Nothing scans table capacity, unrelated processes or empty slots. Scale evidence includes address lookup and violation-queue benchmarks with a large unrelated live population, death-publication ordering at scale, rearmed-work FIFO proofs and a constant-time remaining-work predicate the idle loop can read without taking the gate. Lifecycle admission's fixed memory charge is itself part of scale honesty: because victim and projection capacity are reserved at admission, no later transition can exhaust storage the operation then has to scan for.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        Host tests cover duplicate and rolled-back admission, registration memory inside published footprint, epoch-scoped process access, standing collapse and reread ordering, frozen-admission reclamation marks, terminal-standing attribution races, violation resolution versus jetsam death, publication-order recycling, teardown-completion visibility and the generation-exhaustion retirement rule. The lifecycle layer is compiled as freestanding Embedded Swift with heap allocation disabled for every Tarwin target in the kernel-profile gate, because it is part of the kernel image rather than hosted support code. What these tests do not prove is the memory manager's own teardown, the object space's handle and observer ordering, or the scheduler's consumption of the projection; those owners consume this composition's exact edges and owe their own evidence.
        """#)
    }
}
