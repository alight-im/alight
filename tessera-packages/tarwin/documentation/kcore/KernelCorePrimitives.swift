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
        Bit helpers provide exact scans, checked arithmetic and the splitmix64 avalanche mix used to distribute integer keys. FixedBitset is the flat caller-owned bitmap. FixedSummaryBitset keeps two 64-ary selection trees over caller-owned leaf storage: one tree tracks words containing a set bit and one tracks words containing a clear bit. A third tree keeps exact machine-word population counters, one for every leaf and one for every enclosing 64-way subtree. Mutation repairs one lane per level and first-set or first-clear selection walks the tree rather than scanning all leaf words, while count reads only the population root. rank(before:) sums only the fixed fanout lanes covering complete lower subtrees and select(_:) descends those exact counters to the selected leaf, so both answer population-order queries without scanning unrelated leaf words. Selection, rank and population cost are independent of unrelated bitmap width. Formation normally zeroes the leaves; the preserving form instead treats already seeded leaves as authoritative allocation state and builds every tree from them in one explicitly linear pass, which is the correct shape for boot memory maps and deserialized fixed tables. rebuildSummaryFromLeaves is the same controlled repair operation after serialization or debug corruption, while validate() is the deliberately linear quiescent comparison of every tree lane with those authoritative leaves.
        """#)

        DocText(#"""
        KernelAtomicBitset is the shared-processor bitmap form. Its backing is caller-pinned storage formatted as atomic machine words; setting or clearing one bit is a single atomic read-modify-write in the ordering named by the operation, and claimFirstClear uses compare-exchange so two processors cannot receive the same clear-to-set transition. claimFirstClearRun extends that ownership rule to contiguous allocation runs, including runs crossing word boundaries: every affected word is compare-exchanged only while its word-local part of the run is clear, and a contended multiword attempt rolls back exactly the bits it had already claimed before retrying. clearRunRelease releases an owned run. A run is nevertheless not one multiword atomic publication; observers can transiently see partial claim or rollback states, so the bits may mean unavailable but must not encode coupled state. Its scans are linear in the fixed word count and are snapshots of independent bits, never a pretend multiword atomic value.
        """#)

        DocText(#"""
        KernelAtomicSummaryBitset is the scalable shared-processor selection form. It keeps the authoritative atomic leaf words plus two caller-pinned counter trees, one for words containing a set bit and one for words containing a clear bit. Every lane is a full-width atomic machine word: bottom lanes count matching leaf words in a fixed group of eight and upper lanes count nonzero children. That representation deliberately avoids narrow packed counters, whose transient reordering could wrap and lose a zero crossing under enough concurrent propagation; it spends more summary memory than a packed tree so mutation remains one atomic addition per lane rather than a compare-exchange retry loop against unrelated lanes. Bit mutation exposes the same relaxed, acquire, release, acq_rel and seq-cst ordering spellings as the flat atomic bitset; scans expose relaxed, acquire and seq-cst leaf validation, and claims expose acq_rel and seq-cst ownership forms. A mutation repairs only the bounded path above its leaf word before returning; first-set, first-clear and claim operations descend a tree and validate at most one fixed group of eight leaf words rather than scanning the bitmap. The trees are repair indexes, not a multiword atomic snapshot: while a mutation is still in flight a scan can meet a stale positive lane, validate it and backtrack, but after mutations quiesce the summary is exact. View formation does not mutate storage; the storage initialization helpers already describe an empty bitmap, while leaf bits seeded by another means are indexed by one explicitly bounded rebuild before publication. A successful claim remains exact because ownership is the serialized clear-to-set transition in the leaf word. The validating diagnostic compares every tree lane with the authoritative leaves after the caller proves quiescence; it is deliberately linear and belongs in invariant tests or debug checkpoints rather than selection hot paths. Use it for processor-shared allocation maps and object-present indexes whose selection cost must not follow unrelated bitmap width; use a lock or bespoke multiword protocol when several bits must change or be observed as one coupled state.
        """#)

        DocText(#"""
        Byte primitives perform explicit-width little-endian and big-endian access without depending on host endianness or unaligned host loads. They are the only acceptable spelling when a kernel structure is a wire, firmware or device format. A byte-order helper never licenses an unvalidated buffer extent; callers prove the range first.
        """#)

        DocText(#"""
        validUTF8 is the trust-boundary text check: it decides well-formedness exactly as the Unicode standard's byte-sequence table states it, rejecting overlong forms, surrogate halves, stray continuations, truncated sequences and values above U+10FFFF without decoding, allocating or depending on a Unicode library. Kernel diagnostic names and other bounded metadata arriving from outside the kernel are validated before they are stored or compared, never repaired after the fact. The behavior is pinned against an independent table-driven reference over exhaustive short inputs and randomized mutations, because a validator written once and never compared is exactly the kind of parser a trust boundary cannot afford.
        """#)

        DocText("The allocator interface").docHeading(1).tocID("allocator-interface")

        DocText(#"""
        Section 14.1 fixes the entry points the Swift kernel profile's allocation operations lower to, and kcore owns their exact vocabulary so no kernel subsystem invents a private allocation interface. KernelAllocator is that contract: allocate, allocateCounted and allocateUnique with their size, alignment, type identity and descriptor arguments, reallocate, free, the retain and release of counted references, and the weakNew, weakLoad and weakRelease of weak references. The implementation lives in the memory manager; kcore's protocol is what every kernel consumer writes against, so the allocation behavior of a subsystem is visible at its boundary rather than hidden in a convenient constructor.
        """#)

        DocText(#"""
        Every entry point takes the allocation context explicitly because it is the section 14.5 execution-context contract and never runtime data the allocator may reinterpret: sleepable allocation may wait for reclamation, while any-context allocation is legal with interrupts disabled or spinlocks held and must fail rather than sleep. KernelAllocationRequest is the validated scalar form for fixed-size kernel collections; its initializer refuses a zero size, a zero type identity and a non-power-of-two alignment, because an allocation that cannot name its type defeats the type isolation of section 14.2 and a malformed shape is a kernel programming error, not a small allocation. Returned memory is zero-filled and type-isolated; ownership of the object lifetime rules stays with the allocator implementation, and the request-object spellings on the protocol extension are forwarding conveniences rather than a second contract.
        """#)

        DocText(#"""
        MemoryCachePolicy is the small shared vocabulary of section 13.3 cache policies: writeBack, writeCombining, uncached and device. It lives in kcore because the memory manager, which owns the policy decision, and the architecture packages, which own the translation attribute encoding, must name one type without depending on each other. It carries no behavior; the machine meaning of each policy is entirely the architecture's translation-layer contract.
        """#)

        DocText("Collections").docHeading(1).tocID("collections")

        DocText(#"""
        FixedRing is a fixed-capacity FIFO over initialized caller storage. KernelSPSCRing is the shared single-producer/single-consumer FIFO: the producer publishes a bitwise-copyable element by writing its slot before a release store of the monotonic producer cursor, the consumer acquires that cursor before reading, and the consumer's own release/acquire cursor protocol proves when a slot may be reused. Its batch forms copy a prefix of caller buffers and then advance the corresponding cursor once, so device-ring and IPC-style traffic pays one publication/release per batch rather than per element while retaining exact FIFO order and short-prefix backpressure. Control cursors are cache-line-separated pinned atomic words. The ring is exact only for one producer and one consumer; it is not an MPMC queue and it carries no destructor ownership. Intrusive singly and doubly linked lists provide ownership-exact membership over a pinned node pool. The singly linked form is the smaller link: endpoint insertion and pop, insertion after a live anchor, removal of that anchor's successor, neighbour lookup and first-to-back round-robin rotation are constant-time. Arbitrary removal is honestly named removeByScanning because one link cannot represent the predecessor; constant-time arbitrary removal is the doubly linked form's reason to exist. The doubly linked form also inserts before or after a live anchor and moves a node to either end in constant time, so priority and LRU ownership do not have to be rebuilt through pop-and-reinsert spelling at every call site. Intrusive trees provide ordered unique-key lookup without allocation; lowerBound, upperBound and floor select exact ordered boundaries in tree height rather than scanning the collection, while count, capacity and fullness are externally checkable population evidence. Intrusive hash tables provide fixed-bucket integer-keyed lookup where ordering is unnecessary; the intrusive heap provides duplicate-tolerant priority ordering with exact reverse indexes for cancellation and repair.
        """#)

        DocText(#"""
        KernelVector is the owning contiguous vector for elements that cannot be intrusive. It requires a compiler type identity and an explicit allocator plus allocation context at every operation that can allocate. Growth is geometric, but a failed growth does not move or destroy the existing elements. Ordered insertion and ordered removal are explicit because they shift the tail; swapRemove is the separate constant-position operation for unordered work sets and moves the last element into the hole rather than pretending order was preserved. KernelHashMap is the corresponding non-intrusive integer-keyed map: one allocation for keys, values and occupancy bytes, linear probing, at most three-quarter load, backward-shift removal with no tombstones, and explicit reserve/update allocation contexts.
        """#)

        DocText(#"""
        The choice between fixed and allocating forms is a correctness decision, not merely performance. Use fixed intrusive storage where capacity is owned by an object, table or slab and where overflow must be a visible refusal. Use the explicit-allocation forms only where the subsystem already owns a sleepable or any-context allocation decision and can prove what happens when growth is refused.
        """#)

        DocText("Cost contracts and their evidence").docHeading(1).tocID("cost-contracts")

        DocText(#"""
        Every kcore primitive carries an explicit cost contract, and the contract is part of the mechanism rather than a performance hope. Positional operations — inserting before or after a live list anchor, removing a singly linked anchor's successor, rotating a singly linked head to its tail, moving a doubly linked node to either end, removing an arbitrary heap node, repairing a changed heap priority — are constant or height-bounded because ownership is exact: an attached link in a pinned exclusive pool belongs to the collection, so no membership scan is ever needed. Operations that legitimately follow the live element count, such as order-preserving vector insertion or singly linked removeByScanning, say so in their names or documentation; operations that must not, such as tree boundary selection or hash-table lookup, are written so they cannot.
        """#)

        DocText(#"""
        These contracts are pinned by scale benchmarks, not by inspection. Each benchmark measures the same operation mixture at two populations at least an order of magnitude apart and refuses the build when the per-operation cost grows with the population ratio rather than with the small height or cache-footprint factor the algorithm allows. A scan of unrelated nodes — the classic regression when a membership check, a reverse index or a summary repair is lost — multiplies cost by the population ratio and fails the bound immediately. Positional list mutation, tree boundary selection and insertion-removal churn, binary-heap insert, removal, repair and pop, vector ordered insertion and swap-remove, atomic summary-bitset mutation and selection, fixed summary-bitset exact population and rank/select, context-identity allocation/count/release at the high end of a full space, hash-map lookup, SPSC batch transfer, epoch scan quanta, remote-call drain and translation-shootdown fan-out are each held to this form of evidence. Where a scan is the honest design, as in the flat bitmaps whose width the caller fixes, the contract says the scan is linear in that fixed width instead of pretending a bound it does not have.
        """#)

        DocText(#"""
        The benchmarks deliberately measure mixtures rather than heroic single operations. A heap that is only ever inserted into, or a tree that is only ever queried at one key, can hide a linear repair inside amortized noise; the churn benchmarks keep the population constant, spread keys and priorities across the domain, and force real descents, rebalancing and sifting on every round. Numbers are reported beside their assertion so a regression in the constant factor is visible even before it crosses the ratio bound.
        """#)

        DocText("Per-CPU storage").docHeading(1).tocID("per-cpu-storage")

        DocText(#"""
        PerCPUArray is the indexed form: one initialized element per logical CPU in caller storage. It remains appropriate for data that is logically an array by CPU rather than a replicated linker-section variable. PerCPUVariable is the declaration-facing section form: it binds one immutable layout offset to the replicated block, so kernel users name a typed variable while access remains per-CPU base plus offset. The architecture supplies the CPU number, and migration or interrupt exclusion is never implied by either container.
        """#)

        DocText(#"""
        PerCPUSectionLayout and PerCPUVariableOffset model the profile's replicated per-CPU block layout. Variables are appended in linker order with natural alignment, the same aligned stride is replicated for every CPU, and access is per-CPU base plus a validated offset. requireBlockAlignment lets an architecture state entry-code alignment stricter than any variable's type. The layout validates overflow, alignment and the whole padded block extent; it does not prove that a logical CPU exists or that the current thread cannot migrate.
        """#)

        DocText(#"""
        PerCPUBlock is the storage half of the same contract. It admits one pinned contiguous allocation as an exact array of replicated blocks, keeps page-rounded tail bytes outside the block array, resolves each CPU's base by constant-time arithmetic and resolves typed slots through the layout without scanning variables or processors. The unsafe zeroUsedBytes formats every byte of the block array after the caller proves no live typed value occupies it, including padding so padding cannot become a covert channel; initializeSlot and deinitializeSlot are the explicit typed lifetime edges for variables whose zero bit pattern is not valid, before publication in the per-CPU base register or before type-changing reuse. Slot access still carries the architecture's migration, interrupt and cross-CPU serialization proof.
        """#)

        DocText(#"""
        Architecture packages place their entry-control words as the first variable of their per-CPU section so assembly and Swift share one layout authority. Other kernel packages declare variables behind that control variable rather than inventing private numeric offsets. This is the mechanism section 8.4 requires: per-CPU variables are declared through kcore's storage type and placed in one replicated block, not through architecture-specific integer offsets scattered through the kernel.
        """#)

        DocText("Context identities and remote calls").docHeading(1).tocID("context-identities")

        DocText(#"""
        ContextIDSpace is the bounded lowest-free-first translation-context allocator for designs that explicitly release identifiers. It keeps its authoritative bits in caller-pinned leaf words and a FixedSummaryBitset index in separate caller-pinned words, so allocation, exact population and release repair cost the height of the fixed 64-way tree rather than the machine's ASID or PCID width. A logical capacity that ends inside the final leaf word is exact: the padding bits are marked allocated during formation, can never be selected and are not population. Formation may either zero the leaves or preserve already seeded ownership and build every summary tree in one explicit linear pass, and reserve admits sparse machine-reserved identities without forcing the composition to allocate every lower identity first. ContextIDGenerations is the generation allocator used by the architecture ports: an address space keeps one identifier word, each processor keeps local state, assignment within a generation is lock-free in the common case, and generation rollover keeps only the identifiers processors are actually running. Reuse is never abstract permission to skip translation invalidation; the composition owes the machine-specific invalidation proof.
        """#)

        DocText(#"""
        KernelRemoteCallQueue is the per-processor remote-function-call transport. A request is caller-owned and pinned, posting claims it by compare-exchange, and the empty-to-non-empty transition tells the sender exactly when an inter-processor interrupt is needed. The receiver detaches the queue atomically and drains oldest first. Routine and argument are opaque words because a closed composition dispatch table is checkable kernel code while an arbitrary stored function value is not.
        """#)

        DocText(#"""
        KernelRemoteCallFanout is the multi-target operation over those queues: one CPU asks an exact set of processors to each run one routine once and learns exactly when every one of them has. The fanout owns one pinned request slot per processor, so no unrelated remote-call user can occupy its slots, and one control word admits exactly one operation at a time. Target validation is exact before any mutation — the bitmap is the machine's width in words, names no processor beyond it and names at least one — and a refused operation posts nothing. The evidence bitmaps distinguish a post the target's queue accepted from one that also needs the inter-processor signal because the queue was empty; completion is exact because a slot goes idle only after its routine returns. The fanout never sends signals and never spins: doorbells are the architecture's, and a waiting initiator must keep answering calls made to its own processor, which only the composition can arrange.
        """#)

        DocText("Exact-generation CPU rendezvous").docHeading(1).tocID("cpu-rendezvous")

        DocText(#"""
        KernelCPURendezvous is the machine-independent state machine for operations that must publish one machine-visible transition and then prove that every captured processor repaired its CPU-local state for exactly that generation. The primitive carries no clock, power, diagnostic or architecture policy. Publication, local repair, doorbell delivery, waiting and deadlines stay in the composition because only that composition knows what machine operation is safe.
        """#)

        DocText(#"""
        One reservation word admits one externally serialized generation. Odd tickets are servable generations; even values are idle or explicit cancellation. Explicit targets are validated and copied into caller-pinned scratch before publication; publication runs before any per-CPU mailbox request, and the initiating target performs its local half before remote delivery is accepted. Completion therefore means acknowledgment after CPU-local repair for every captured target, never merely accepted delivery. Target service itself samples the mailbox, runs the composition's idempotent CPU-local closure and attempts exact acknowledgment only after that closure returns; local refusal leaves the ticket outstanding and cancellation or supersession is reported separately. The mailbox is evidence rather than a service-in-progress mutex: the composition owes non-reentrant delivery on one CPU or a CPU-local half safe under the concurrency its delivery path permits. A composition that needs stronger remote execution evidence must make its target service routine produce it.
        """#)

        DocText(#"""
        The failure boundary is explicit. A repairable generation that fails before activation retires its ticket as uncertainty and withdraws every exact mailbox request before the reservation is released; a target already inside its local half can finish, but the stale acknowledgment cannot become evidence. An irreversible generation activates before delivery, so a refused doorbell remains active and retry scans exactly the captured entries still owing that ticket. Abandonment first preserves a generation that is already complete. Otherwise it withdraws the exact ticket while the reservation remains held, so stale target service cannot satisfy a later repair generation. Explicit target capture makes start, polling, retry, progress and abandonment cost the target population rather than machine width. Diagnostic progress counts captured entries without performing the terminal transition, so deadline policy can observe a stuck generation without accidentally completing or cancelling it.
        """#)

        DocText("Evidence collection from running processors").docHeading(1).tocID("cpu-evidence")

        DocText(#"""
        KernelCPUEvidenceCollection is the machine-independent algebra for observing machine state that exists only inside running processors. Clock-skew measurement, performance-counter reaping and cache or translation diagnostic capture share one shape: every captured processor must write its own bounded sample for exactly one generation, and the collection is evidence only where each write is exact. The fanout proves routines ran but carries nothing back, the rendezvous orders machine-visible transitions but deliberately owns no payload, and the stop board captures bytes only from stopped processors. kcore owns the missing observation algebra; what is sampled, how delivery is signalled and how long to wait remain composition decisions because only the composition knows what machine state is safe to read.
        """#)

        DocText(#"""
        Formation binds one caller-pinned payload region of a fixed nonzero byte count per logical CPU in dense CPU order beside the mailbox table and generation scratch. Because collection publishes nothing machine-visible there is no irreversible form: a refused sampler or initial delivery retires the generation as exact rollback, withdrawing every exact mailbox request while the reservation is still held. A target writes its complete sample into its own pinned stride and acknowledges only after the sampler returns true, so neither accepted delivery nor a refused or superseded sampler ever becomes evidence. The composition owes one homogeneous sampler meaning per generation — bytes written by different samplers cannot be one exact sample of machine state — and non-reentrant or concurrency-safe delivery on one CPU, because the mailbox is evidence rather than a service-in-progress mutex.
        """#)

        DocText(#"""
        Copy-out is exact per-mailbox evidence rather than generation membership alone. It refuses unless the presented ticket is the generation the fixed scratch currently describes and one that actually activated, the mailbox completed exactly that ticket, the CPU was a captured target and a double validation brackets the byte copy. The activation gate is what keeps exact rollback honest: bytes that reached a mailbox behind a generation that never activated are real memory writes but never evidence, so a failed begin closes the superseded generation's copy window without opening its own. An acknowledged target's bytes remain valid evidence after abandonment, while bytes written by a sampler whose acknowledgment was never accepted never satisfy copy-out. Begin, polling, retry, progress, abandonment and copy-out all cost the captured target population rather than machine width or transition history.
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

        DocText("Secondary processor entry evidence").docHeading(1).tocID("cpu-entry")

        DocText(#"""
        KernelCPUEntryBoard is the fixed kernel-memory rendezvous for secondary processor startup. Firmware acceptance that a start operation was issued is not evidence that the processor reached kernel code. The board therefore separates control-plane expectation from arrival evidence: each accepted processor must publish its security evidence first, and only then publish kernel entry. The architecture entry composition must bind each publication to the processor executing it; the board carries the resulting evidence but cannot authenticate the identity by itself. Arrival without a live expectation is terminal corruption evidence rather than a processor the control plane may silently adopt.
        """#)

        DocText(#"""
        Arriving processors write their own arrival order. One machine-wide atomic ticket makes completed entries unique and contiguous, while the finite interval between ticket allocation and state publication is treated as uncertainty instead of a partial order. Nested or interrupted publishers observe finite security and entry transition ownership distinctly from completed evidence. Boot's deadline scans read only the compact expected-CPU list and distinguish a processor missing security evidence from one whose security evidence is complete but kernel entry is missing. Signalling, retry and deadline policy remain composition decisions; the board carries only the evidence those decisions consume.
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
