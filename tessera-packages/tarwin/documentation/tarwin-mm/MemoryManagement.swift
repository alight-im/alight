import DocKit

/// Conceptual architecture of Tarwin's memory-management package: virtual
/// memory, memory objects, backing ownership, compression, reclaim and kernel
/// allocation as one ownership system rather than independent mechanisms.
@DocPage(title: "Tarwin memory management", path: "tarwin/memory")
enum TarwinMemoryManagementGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin memory management is one ownership system. Memory objects own logical pages; physical frames, compressed blocks, swap slots and pager leases own backing storage; address spaces own virtual placement; translation owners publish processor and device access; the fault director proves exactly which consumers may still reach backing before that backing is mutated; the pressure pass ages, compresses, evicts, purges and swaps only after that proof. Treating any one of those pieces as a self-contained cache or allocator loses the invariant that makes the others correct.
        """#)

        DocText("Virtual memory and memory objects").docHeading(1).tocID("virtual-memory")

        DocText(#"""
        A memory object is the logical owner of pages. Anonymous memory begins as demand-zero, file memory begins as a pager lease, copy-on-write shares a frame until write separation, and cache policy or purge state is object metadata rather than a property of the physical frame. User address spaces place object pages at virtual addresses through fixed mapping trees whose split, merge, protect, decommit and query operations are exact range operations. A virtual address is never backing ownership: it is only a consumer of whatever backing the object page owns at one serialized instant.
        """#)

        DocText(#"""
        Fault handling is therefore a transaction, not a table update. The memory owner first snapshots the mapping and backing under serialization. Demand-zero allocation, copy-on-write separation, private-file copy, pager read and write-upgrade then execute through the backing-completion contract. Publication happens last. The production publication bridge reacquires the generation-qualified object named by backing evidence, validates that the memory owner still names the same backing storage, writes exactly the faulting page through the real translation owner, and answers the director in the same serialized critical section. If translation-table capacity, reverse-index capacity or backing handoff evidence is unavailable, the access fails closed as a table refusal rather than publishing a partial or unaccounted translation.

        Frame exhaustion is deliberately outside that transaction. A directed CPU or device attempt first finishes or withdraws without publishing, then the servicing thread waits on the pressure machine with the memory lock released. Reclamation work, not a timeout, is what permits retry; the retry is a fresh directed fault with new backing, epoch, consumer-admission and large-page evidence. Device publication is consequently single-shot: the joint PRI/ATS publication operation is never invoked for an attempt that only discovered frame exhaustion, and the first retry that reaches publication is the request's one answer. Reclamation exhaustion or interruption becomes backing-failure evidence rather than an invented mapping.
        """#)

        DocText("Backing identity and revocation").docHeading(1).tocID("backing-revocation")

        DocText(#"""
        Backing identities are typed storage keys. Resident frames, compressed blocks, swap generations and pager leases deliberately occupy separate namespaces because equal integers in different storage systems are not the same backing. Logical object evidence is generation-qualified so a serialized composition can reacquire exactly the object generation that reached the storage while a stale generation remains invalid. Equality of backing identities is still the typed storage key alone: sharing and revocation are properties of storage, not of whichever object entry faulted first. Every published translation is a relation between one backing identity, one consumer and one virtual address, with write and execute authority recorded separately. CPU contexts, device page-request consumers and device translated-access consumers are distinct consumer identities.
        """#)

        DocText(#"""
        The reverse index is fixed-capacity and exact-chain. It answers which consumers translate one backing page and which backing pages one consumer translates without scanning unrelated mappings. Capacity is reserved before a translation owner publishes and committed only after publication succeeds. Removal after unmap, protect or teardown forgets exactly the consumer relations in the affected virtual range. A continuing veneer over already initialized records lets the fault director and translation decorator share one serialized index; constructing a second index would make revocation enumerate an empty or partial consumer set while live translations remained reachable.

        `KernelMemorySpace.directedPageFault` is the production synchronous CPU-fault composition of that coordination. It begins from the serialized mapping/backing snapshot, drains translation revocation in fixed quanta using exactly the director's write, execute or all-consumer scope, performs demand-zero, copy, pager, decompression and swap-in backing completion through the memory owner, and publishes through the generation-qualified bridge. Replacement frames are placed inside the transparent extent before backing mutation, and publication re-proves large-page population and physical contiguity after the mutation; the fault that completes an extent can therefore merge it without ever trusting stale lookup evidence.

        `KernelMemorySpace.directedDeviceFault` applies the same transaction to an authenticated PRI or ATS request. The device/IOMMU owner supplies a joint publication operation rather than a notification callback: it may prepare its response, invoke the memory owner's shared-table publication closure, complete the device-visible answer and then return proof naming exactly the consumer, faulting page and permission. Because shared virtual addressing writes the process page table itself, the director indexes both the device consumer and an independent CPU companion relation. PASID or ATC teardown can drop the device lifetime without pretending the processor's table entry disappeared, while backing revocation still invalidates both lifetimes before storage is reused.
        """#)

        DocText(#"""
        Reclamation and backing mutation are bounded revocation protocols. The director enumerates only the consumers in the required scope, invalidates a bounded batch, removes each relation and unpublished consumer count in one serialized completion, and permits mutation only when the exact count reaches zero. Read-only consumers do not block a write-authority revocation they do not hold; all consumers block storage reuse. Refusal rewinds the retry cursor to the refused relation rather than silently dropping it.
        """#)

        DocText(#"""
        Cache-policy mutation is an object operation rather than a first-mapping permission gate. Mapping history cannot make caching attributes safe, because the hazard is mixed attributes of one physical frame. `Memory.setCachePolicy` therefore validates the object domain, treats a shared window as a name for its whole backing object rather than merely the window's pages, revokes every processor translation and shared-virtual device translation of every backing page in the same revocation class as backing migration, and only then changes the object or separates copy-on-write frames. A refused shootdown leaves policy unchanged; translations already withdrawn simply fault again. Fault publication does not trust the policy captured when backing work began: the generation-qualified publication bridge re-reads the serialized object's live cache policy immediately before writing the processor table entry or answering PRI/ATS. That ordering lets a mapping remain semantically valid across the operation while guaranteeing that no consumer retains or republishes the old attribute.
        """#)

        DocText("Memory-health evacuation").docHeading(1).tocID("memory-health")

        DocText(#"""
        Correctable memory errors are backing-mutation events, not allocator hints. The scalable buddy health inventory keeps one fixed error record per 64-page leaf and resolves a report through the same exact physical-address hash used for allocation free: an unaligned machine-check address is attributed to its containing page, its saturating corrected count is updated and threshold-crossing retirement is marked in the leaf before allocation can reuse it. Lookup cost is the leaf's collision chain, not machine memory size or error history. When the platform health monitor decides that an occupied evacuable RAM frame must be retired, the memory object layer first proves the frame's exact reverse ownership list and refuses pinned DMA memory, inconsistent ownership and nontransparent physical positions. Physical/device memory and reserve memory still owned by a live contiguous object are nontransparent; reserve memory owned only by copy-on-write clones after that object's destruction has no placement contract left and evacuates transparently. The composition then revokes every processor translation and invalidates every device translation for each object entry sharing the frame. Only after that proof does evacuation allocate one ordinary replacement frame, copy the page and its memory tags, preserve dirty state, access age and frozen-reclaim priority, and retarget exactly the entries that owned the source. Copy-on-write sharing therefore remains sharing: every owner names the replacement together rather than receiving an accidental private copy.
        """#)

        DocText(#"""
        Retirement is deliberately not release. The source frame never re-enters a buddy list, large-page reservation or contiguous reserve. If it lay inside a partially populated transparent-large-page reservation, exactly that reservation is first dismantled into ordinary free frames so reservation accounting never develops a hidden unusable hole. The source is then erased, removed from resident-age membership and recorded as permanently health-retired: total ordinary memory supply decreases by one even though no object references the frame. Failure ordering is fail-closed: revocation refusal, pins, corruption evidence or replacement-frame exhaustion leave backing ownership unchanged, while translations already revoked are simply faulted back if the access remains valid.

        An uncorrectable error is different: there are no valid bytes to move. The logical entry becomes failed backing in place, victim processes are collected from the exact mappings before the first revocation, every consumer translation is revoked and the frame is retired permanently without being copied. Process termination is handed off after the memory lock is released, carrying the generation-qualified victim and physical page needed for the `MemoryError` crash report. Failed backing then fails closed forever rather than becoming demand-zero, reread file bytes or reusable memory.
        """#)

        DocText("Compression, swap and reclaim").docHeading(1).tocID("reclaim")

        DocText(#"""
        Compression is backing migration with identity preservation. LZ4 is the foreground reclaim codec because latency matters; zstd recompression is background maintenance because density matters. Both representations are the standard interchange formats rather than kernel-private dialects: malformed LZ4 block structure, truncated input, output-capacity excess and LZ4 end-of-block violations are refused before compressed bytes can become backing evidence. Compressed blocks carry age, codec, slot and generation evidence. Moving a block during shard evacuation preserves its identity, so object owners do not retarget and translations do not change. Swap is a further backing migration of the coldest compressed memory, protected by the boot swap key, nonce generation and slot ledger. Restoration consumes exactly the generation admitted by the fault. In the production directed CPU path, decompression and swap-in finish through the memory owner's backing-completion edge before the generation-qualified publication bridge writes the processor translation; bytes therefore never become visible through a table before the object has been retargeted to the restored resident frame.

        Write-out capacity is governed before victim conversion. Fixed-stride swap slots are sized at boot as a fraction of RAM and grow by doubling toward their ceiling when free capacity crosses the low-water mark; the governed rung measures the ledger exactly, extends through the TRFS owner before committing the batch and publishes only slots the geometry actually adopted. Growth failure caps future capacity without invalidating already published slots. That capacity edge is joined to the same virt ownership transfer as conversion itself: compressed consumers are still revoked in bounded quanta before ciphertext is committed, and the compressed backing epoch closes only after object ownership names the swap slot.
        """#)

        DocText(#"""
        The pressure pass is measured and ordered. Its aging clock counts elapsed pressure-thread passes; when an epoch opens, resident and compressed aging run before availability is snapshotted. The planner orders volatile purge, clean file eviction, anonymous compression and compressed swap, with underproduction inherited inside the same serialized pass. Free memory is measured after the work. If memory remains critical, availability is refreshed before escalation may claim that the means of reclamation are exhausted. Jetsam is therefore evidence of exhaustion, not a substitute for an untried rung.
        """#)

        DocText(#"""
        Aging, recompression and evacuation share one physical epoch and bounded maintenance quantum. Recompression has priority because it shrinks storage in place; victim-shard evacuation receives only operations left in that quantum and only after clean recompression evidence. A failed conversion, transfer or victim selection suppresses evacuation for the turn so background movement cannot hide an ownership invariant failure. Recompression changes compressed byte extent even though it preserves backing identity, so the serialized maintenance edge republishes absolute pool accounting after the batch; directories therefore observe exact live-byte and live-block totals without having to infer whether the owner-aware batch found work.
        """#)

        DocText("Tagged user copies").docHeading(1).tocID("tagged-user-copies")

        DocText(#"""
        User memory tagging is logical object state, not only a processor-side trapping mode. A kernel copy crosses the boundary at which user bytes become object bytes, so the memory owner validates every touched allocation granule before the machine's copy primitive moves the first byte of that copy. The virtual lookup uses the architecturally untagged address while the low four bits of the pointer's top byte supply the expected allocation tag. Holes, wrong permissions, absent logical tag state and mismatches all fail closed. Only after that validation does the copy cross into the machine primitive, using the architecturally untagged address that range validation and user-memory access understand. Writability follows the direction of the copy: user-to-kernel copies validate the source for reading; kernel-to-user copies validate and resolve the destination for writing.

        Validation is backing-transparent. Each object page is resolved through the composition's complete backing ownership before its tag nibble is inspected, so a cold compressed or swapped page is restored with the tags compression and swap preserved rather than being treated as untagged or invalid. The backing-transparent `readTagged` and `writeTagged` object operations apply the same rule to kernel clients that address object contents logically: restoration happens first, every touched granule is checked, and no byte moves when restoration or validation fails. The machine hook `userMemoryTaggingActive` is deliberately a process-class policy answer, not a guess from the architecture enumeration: x64, rv64 and aarch64 without MTE keep the untagged fast path, while an MTE composition enables exact prevalidation for a process in a tag-checking mode. The architecture's own checking remains authoritative for processor accesses; the memory-owner validation is what prevents a kernel copy primitive from becoming an unchecked bypass and gives the copy its all-or-nothing boundary.
        """#)

        DocText("Kernel memory allocation").docHeading(1).tocID("kernel-allocation")

        DocText(#"""
        Kernel allocation is separate from user backing ownership but shares the same pressure contract. The kernel heap is fixed storage carved into per-CPU magazine caches, size-class slabs, large guarded mappings and contiguous reserve arenas. Magazine lookup is exact in CPU, type bucket and size class: a miss only falls through to the slab layer and never consumes or relabels the fixed cache front, preserving the type separation that keeps a dangling pointer from reaching another type. Quarantine delays reuse so use-after-free is detected before type confusion becomes silent corruption. Hardware memory tagging, where admitted, gives allocations random tags and validates granules at the platform boundary; a composition that cannot draw or store a tag fails closed rather than weakening the tag policy.
        """#)

        DocText(#"""
        Sleepable allocation may wait on reclamation tickets. The allocator and the `KernelHeapHandle` through which kernel subsystems use it expose that behavior uniformly for raw, counted, unique and reallocate entries in both native-argument and request forms: `AnyContext` remains exactly one non-sleeping attempt, while `Sleepable` repeats the same allocator entry only after the pressure machine reports newly freed memory. Reallocation failure remains atomic for the caller, so a retry never turns an old live allocation into lost or half-copied storage. The heap handle drops its lock before sleeping, so reclamation can enter the same heap while the caller waits. The pressure thread answers tickets only after measurable work or exhaustion evidence, never merely because time passed. This separation is what lets memory pressure free user backing without turning every kernel allocation into a locking inversion.
        """#)

        DocText("Evidence boundaries").docHeading(1).tocID("evidence-boundaries")

        DocText(#"""
        Package tests prove object, fault, compression, swap, reverse-index, pressure-policy and allocator behavior at their own boundaries. Hosted tests prove those mechanisms against the hosted machine where the bridge exists. Neither evidence class is yet proof of a linked production kernel booting on hardware. The correct implementation order is therefore exact ownership composition first, then machine integration; a green isolated mechanism is not license to bypass revocation, handoff or footprint accounting in the composition.
        """#)
    }
}
