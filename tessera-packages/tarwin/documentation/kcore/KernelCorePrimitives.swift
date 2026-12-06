import DocKit

/// Conceptual reference for kcore's fixed-storage kernel primitives: what the
/// package owns, how ownership is represented, and how a composition chooses
/// between the primitive families.
@DocPage(title: "kcore kernel primitives", path: "tarwin/kcore/primitives")
enum KernelCorePrimitives {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        kcore is the kernel standard-library layer below every Tarwin kernel subsystem. It is not a utility package in the hosted Swift sense: every primitive has explicit storage ownership, explicit execution-context rules and exact failure behavior suitable for a kernel compiled as Embedded Swift with implicit allocation disabled. The package never imports a K framework and never depends on the host Synchronization module.
        """#)

        DocText(#"""
        The central rule is that primitive memory is mechanism memory. A collection does not decide later where its nodes live; the composition pins node, bucket, bitmap, queue or workspace storage first and the primitive formats or interprets that storage. Types that are allowed to grow, notably KernelVector and KernelHashMap, still allocate only when the caller passes an allocator and an allocation context to the operation that can grow. A refused allocation leaves the old value intact. There is no hidden autoreleasing, resizing, boxing or runtime dependency behind a convenient spelling.
        """#)

        DocText("Ownership model").docHeading(1).tocID("ownership-model")

        DocText(#"""
        Fixed kernel collections are noncopyable values over pinned memory. The initializer validates the shape it can validate locally: capacity, power-of-two constraints, alignment, disjointness where the API can know it, and nonzero type identity where type isolation requires it. The caller still owns the external invariant that the memory is pinned, exclusive and live for the primitive's lifetime. Those invariants are not decoration. They are the distinction between a kernel data structure and a type-confused alias of freed memory.
        """#)

        DocText(#"""
        A primitive with no allocation path generally has no deinit ownership either. Its lifetime ends when the composition proves no processor can still reach the pinned storage. A primitive with explicit allocation ownership, such as KernelVector or KernelHashMap, has an explicit destroy(allocator:) operation because a noncopyable fixed-layout collection cannot safely capture a type-erased allocator and release it implicitly. Dropping live ownership is a programming error, not a convenience leak.
        """#)

        DocText(#"""
        Intrusive collections make object membership exact. The node or link is part of the object, the object owner decides when it is initialized, and insertion/removal never copies the object into container storage. Duplicate membership is refused or is a caller bug according to the primitive's contract. Non-intrusive forms exist only where the element cannot carry a link or where copying a small value is the correct semantics.
        """#)

        DocText("Atomics and ordering").docHeading(1).tocID("atomics-and-ordering")

        DocText(#"""
        KernelAtomicUInt32, KernelAtomicUInt64 and KernelAtomicRawPointer lower directly to compiler atomic operations. Ordering is part of the operation name rather than runtime data: relaxed, acquire, release, acq_rel and seq-cst forms are distinct, so a state machine says at the call site which publication or acquisition edge it relies on. The raw-pointer form stores one machine word and carries no object ownership, pinning or type proof.
        """#)

        DocText(#"""
        Standalone system-scope fences are kernelMemoryFenceAcquire, kernelMemoryFenceRelease, kernelMemoryFenceAcqRel and kernelMemoryFenceSeqCst. They exist for multiword lock-free state machines where no single atomic access carries both directions of ordering, most importantly the validation side of a sequence lock. They are not MMIO completion, cache-maintenance or translation-synchronization barriers; architecture code must still use the architected barrier for those machine effects.
        """#)

        DocText(#"""
        The normal choice is the weakest operation that proves the algorithm's edge. Release publishes, acquire observes a publication, acq_rel both publishes and acquires in one read-modify-write, and seq-cst is reserved for state machines that need a total order across independent atomics. Relaxed operations are correct only when surrounding ordered operations or external synchronization already establish the proof.
        """#)

        DocText("Fixed bits and bytes").docHeading(1).tocID("bits-and-bytes")

        DocText(#"""
        Bit helpers provide exact scans, checked arithmetic and the splitmix64 avalanche mix used to distribute integer keys. FixedBitset is the flat caller-owned bitmap. FixedSummaryBitset keeps two 64-ary summary trees over caller-owned leaf storage: one tree tracks words containing a set bit and one tracks words containing a clear bit. Mutation and first-set or first-clear selection walk the tree rather than scanning all leaf words, making selection cost independent of unrelated bitmap width.
        """#)

        DocText(#"""
        KernelAtomicBitset is the shared-processor bitmap form. Its backing is caller-pinned storage formatted as atomic machine words; setting or clearing one bit is a single atomic read-modify-write in the ordering named by the operation, and claimFirstClear uses compare-exchange so two processors cannot receive the same clear-to-set transition. claimFirstClearRun extends that ownership rule to contiguous allocation runs, including runs crossing word boundaries: every affected word is compare-exchanged only while its word-local part of the run is clear, and a contended multiword attempt rolls back exactly the bits it had already claimed before retrying. clearRunRelease releases an owned run. A run is nevertheless not one multiword atomic publication; observers can transiently see partial claim or rollback states, so the bits may mean unavailable but must not encode coupled state. Its scans are linear in the fixed word count and are snapshots of independent bits, never a pretend multiword atomic value.
        """#)

        DocText(#"""
        KernelAtomicSummaryBitset is the scalable shared-processor selection form. It keeps the authoritative atomic leaf words plus two caller-pinned counter trees, one for words containing a set bit and one for words containing a clear bit. Bit mutation exposes the same relaxed, acquire, release, acq_rel and seq-cst ordering spellings as the flat atomic bitset; scans expose relaxed, acquire and seq-cst leaf validation, and claims expose acq_rel and seq-cst ownership forms. A mutation repairs only the bounded path above its leaf word before returning; first-set, first-clear and claim operations descend a tree and validate at most one fixed group of eight leaf words rather than scanning the bitmap. The trees are repair indexes, not a multiword atomic snapshot: while a mutation is still in flight a scan can meet a stale positive lane, validate it and backtrack, but after mutations quiesce the summary is exact. View formation does not mutate storage; the storage initialization helpers already describe an empty bitmap, while leaf bits seeded by another means are indexed by one explicitly bounded rebuild before publication. A successful claim remains exact because ownership is the serialized clear-to-set transition in the leaf word. Use it for processor-shared allocation maps and object-present indexes whose selection cost must not follow unrelated bitmap width; use a lock or bespoke multiword protocol when several bits must change or be observed as one coupled state.
        """#)

        DocText(#"""
        Byte primitives perform explicit-width little-endian and big-endian access without depending on host endianness or unaligned host loads. They are the only acceptable spelling when a kernel structure is a wire, firmware or device format. A byte-order helper never licenses an unvalidated buffer extent; callers prove the range first.
        """#)

        DocText(#"""
        validUTF8 is the trust-boundary text check: it decides well-formedness exactly as the Unicode standard's byte-sequence table states it, rejecting overlong forms, surrogate halves, stray continuations, truncated sequences and values above U+10FFFF without decoding, allocating or depending on a Unicode library. Kernel diagnostic names and other bounded metadata arriving from outside the kernel are validated before they are stored or compared, never repaired after the fact. The behavior is pinned against an independent table-driven reference over exhaustive short inputs and randomized mutations, because a validator written once and never compared is exactly the kind of parser a trust boundary cannot afford.
        """#)

        DocText("Collections").docHeading(1).tocID("collections")

        DocText(#"""
        FixedRing is a fixed-capacity FIFO over initialized caller storage. KernelSPSCRing is the shared single-producer/single-consumer FIFO: the producer publishes a bitwise-copyable element by writing its slot before a release store of the monotonic producer cursor, the consumer acquires that cursor before reading, and the consumer's own release/acquire cursor protocol proves when a slot may be reused. Control cursors are cache-line-separated pinned atomic words. The ring is exact only for one producer and one consumer; it is not an MPMC queue and it carries no destructor ownership. Intrusive singly and doubly linked lists provide ownership-exact queues and membership removal. Intrusive trees provide ordered unique-key lookup without allocation; intrusive hash tables provide fixed-bucket integer-keyed lookup where ordering is unnecessary; the intrusive heap provides duplicate-tolerant priority ordering with exact reverse indexes for cancellation and repair.
        """#)

        DocText(#"""
        KernelVector is the owning contiguous vector for elements that cannot be intrusive. It requires a compiler type identity and an explicit allocator plus allocation context at every operation that can allocate. Growth is geometric, but a failed growth does not move or destroy the existing elements. KernelHashMap is the corresponding non-intrusive integer-keyed map: one allocation for keys, values and occupancy bytes, linear probing, at most three-quarter load, backward-shift removal with no tombstones, and explicit reserve/update allocation contexts.
        """#)

        DocText(#"""
        The choice between fixed and allocating forms is a correctness decision, not merely performance. Use fixed intrusive storage where capacity is owned by an object, table or slab and where overflow must be a visible refusal. Use the explicit-allocation forms only where the subsystem already owns a sleepable or any-context allocation decision and can prove what happens when growth is refused.
        """#)

        DocText("Per-CPU storage").docHeading(1).tocID("per-cpu-storage")

        DocText(#"""
        PerCPUVariable is the indexed form: one initialized element per logical CPU in caller storage. It remains appropriate for data that is logically an array by CPU rather than a replicated linker-section variable. The architecture supplies the CPU number, and migration or interrupt exclusion is never implied by the container.
        """#)

        DocText(#"""
        PerCPUSectionLayout and PerCPUVariableOffset model the profile's replicated per-CPU block. Variables are appended in linker order with natural alignment, the same aligned stride is replicated for every CPU, and access is per-CPU base plus a validated offset. requireBlockAlignment lets an architecture state entry-code alignment stricter than any variable's type. The layout validates overflow, alignment and block bounds; it does not prove that a logical CPU exists or that the current thread cannot migrate.
        """#)

        DocText(#"""
        Architecture packages place their entry-control words as the first variable of their per-CPU section so assembly and Swift share one layout authority. Other kernel packages declare variables behind that control variable rather than inventing private numeric offsets. This is the mechanism section 8.4 requires: per-CPU variables are declared through kcore's storage type, not through architecture-specific integer offsets scattered through the kernel.
        """#)

        DocText("Context identities and remote calls").docHeading(1).tocID("context-identities")

        DocText(#"""
        ContextIDSpace is the bounded lowest-free-first translation-context bitmap for designs that explicitly release identifiers. ContextIDGenerations is the generation allocator used by the architecture ports: an address space keeps one identifier word, each processor keeps local state, assignment within a generation is lock-free in the common case, and generation rollover keeps only the identifiers processors are actually running. Reuse is never abstract permission to skip translation invalidation; the composition owes the machine-specific invalidation proof.
        """#)

        DocText(#"""
        KernelRemoteCallQueue is the per-processor remote-function-call transport. A request is caller-owned and pinned, posting claims it by compare-exchange, and the empty-to-non-empty transition tells the sender exactly when an inter-processor interrupt is needed. The receiver detaches the queue atomically and drains oldest first. Routine and argument are opaque words because a closed composition dispatch table is checkable kernel code while an arbitrary stored function value is not.
        """#)

        DocText("Intrusive multi-producer queues").docHeading(1).tocID("intrusive-mpsc")

        DocText(#"""
        KernelIntrusiveMPSCQueue is the general constant-time transport for many producers and one serialized consumer. Producers publish caller-owned link cells with an atomic head exchange and predecessor-link release store; the consumer advances a private tail and can process a bounded quantum however deep the queue becomes. The queue distinguishes empty from a producer whose head claim is visible but whose link is not, because treating that transient state as empty would turn a correct producer into lost work.
        """#)

        DocText(#"""
        Its permanent stub cell is a memory-lifetime mechanism rather than sentinel convenience. Before ownership of a real node transfers to the consumer, the queue tail advances beyond that node. The consumer may therefore destroy or free the object inside its callback without leaving the queue with a dangling predecessor link. Reuse is permitted only after this ownership transfer; a cell still linked in the queue is not spare storage.
        """#)

        DocText("Translation shootdown coordination").docHeading(1).tocID("translation-shootdown")

        DocText(#"""
        KernelTranslationShootdown is the machine-independent evidence state machine for section 18.3 TLB maintenance. It does not know how an architecture invalidates a translation, whether a broadcast instruction exists, or how an inter-processor interrupt is sent. Those operations stay in the architecture composition. kcore owns the parts that are easy to get subtly wrong: one generation reservation, exact target capture, mailbox publication before signalling, local invalidation before acknowledgment, completion only after every captured target, and exact withdrawal when memory ownership abandons a target.
        """#)

        DocText(#"""
        Target residency is captured at start. The explicit-target form copies an already materialized CPU set into caller-pinned scratch, so start and completion cost the number of targets rather than unrelated processors; the predicate form is for compositions that do not already carry that set. Duplicate explicit entries are signalled as supplied but cannot impersonate another CPU because completion always reads the mailbox named by the entry. The target half, serveTarget, samples the exact ticket owed by its own CPU mailbox, performs the architecture invalidation first and only then acknowledges. A ticket superseded by abandonment or retry is explicit uncertainty, never evidence for either generation.
        """#)

        DocText(#"""
        Broadcast invalidation is used only when it is synchronous completion evidence for every captured target. IPI delivery is merely acceptance of delivery: completion still requires per-CPU acknowledgment. Abandonment is therefore deliberately not success. It withdraws the exact ticket so memory ownership can retry instead of waiting forever behind a removed or nonresponsive CPU, while backing remains unsafe until the repair generation completes.
        """#)

        DocText("Static stack analysis").docHeading(1).tocID("stack-analysis")

        DocText(#"""
        KernelStackAnalysisWorkspace consumes a dense compiler call graph in caller-pinned storage. It validates every node and edge, finds strongly connected components without recursion, charges direct recursion and bounded mutually recursive components by their stated activation limits, and computes a linear worst-depth result. kernelStackDepthWithinBudget applies the section 8.3 eighty-percent stack budget exactly.
        """#)

        DocText(#"""
        This analyzer is intentionally input-agnostic. It does not guess frame sizes, scan a linked image or trust a depth annotation. The build must supply compiler-derived frames and edges plus explicitly stated recursion bounds; malformed input fails the whole analysis because one dropped edge could hide the deepest path.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        Host tests, parity models and scale tests prove mechanism behavior, but they are not acceptance that a linked kernel uses the primitive correctly. The stronger evidence chain is the package's kernel-profile compile gate, the whole-image tarwin-kernel-check run, architecture object inspection and a booted target composition. Treat each class as distinct evidence in the coverage ledger rather than allowing a green host test to imply kernel acceptance.
        """#)
    }
}
