import DocKit

/// Specification audit for §14, Kernel memory allocation. Status: Partial.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 19131–19611.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§14 Kernel memory allocation — Partial", path: "tarwin/spec-audit/foundation/14-kernel-memory-allocation")
enum SpecAudit14KernelMemoryAllocation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Partial")
            .docAttribute("audit-status", "partial")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs. A parent bullet continuation that resumes after nested rows is a separate unlisted node whose zero-based parent level is carried in `audit-continuation-level` metadata; its minimum continuation indentation is structural and removed, while every other continuation indentation remains exact. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 19131–19611. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "19131-19611")
            .docAttribute("audit-source-sha256", "21347aa01cfd4aae29d42c1da8adfaa2de8f4096ea266c90cf23ec0f25302e64")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Folded at 16204 (the change of 16165; read, not run), §14.3. The hosted
          memory-tagging bridge supplies the `MemoryTagPlatform` a tagged kernel heap
          can use without making the heap understand machine storage or the machine
          understand allocation policy. Allocation away from a CPU is a composition
          error rather than an occasion to substitute a fixed tag. This is hosted
          composition evidence only. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "19133-19138")

        DocMarkdown(#"""
        Folded at 13072 (the change of 12998; read, not run), the evidence side
          of §14 and §34.1's Allocator suite. Each allocator guest case now wraps
          its finite observation sequence in a strict `tarwin-allocator-health`
          capture and emits a completion outcome; the collector requires exactly
          the behavior row belonging to the case and treats incomplete evidence
          as unverified rather than pass (`conformance/guest/Sources/GuestCases/Allocator.swift`,
          `conformance/Sources/Acceptance/AllocatorHealth.swift`). This improves
          evidence accounting only; it adds no allocator mechanism and is not an
          observed target pass.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "19140-19148")

        DocMarkdown(#"""
        §14.1: `tarwin-mm/Sources/TarwinMM/AllocatorEntries.swift:305`.
          §14.3: quarantine and retagging `AllocatorStructure.swift:22`, `:193`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "19149-19150")

        DocMarkdown(#"""
        §14.4: per-CPU caches and per-CPU page lists both take the §32 limit of
          4,096 CPUs (`AllocatorStructure.swift:36`, `BuddySet.swift`); page-list
          fallback to another CPU is indexed, not a walk of every CPU (MM-184).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "19151-19153")

        DocMarkdown(#"""
        §14.4 ("the page allocator is a buddy allocator"): the memory-object
          frame pool is a buddy allocator too, with orders up to 2^18 frames
          (MM-188); `frameAllocationAndReleaseCostFollowsBuddyOrdersNotPoolSize`
          holds each allocation and release to one list operation per order.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "19154-19157")

        DocMarkdown(#"""
        Since MM-236 the boot-reserve half of the page allocator is not limited
          to one 64-page leaf: `PerCPUBuddySet.allocateContiguous` composes an
          order above 6 as one aligned run of adjacent whole reserve leaves,
          proves adjacency by exact lookup, records the run order in fixed leaf
          metadata so a smaller-order free cannot return half of it, and never
          inspects ordinary or fragmented reserve leaves as candidates
          (`BuddySet.swift`). Tests `ContiguousBuddyTests.swift` cover aligned
          placement, fragmentation, exact-order free, 4 KiB and 16 KiB leaves,
          and independence from unrelated ordinary memory. Since MM-237 the
          linked kernel's memory stage reserves the highest-address suffix of
          buddy leaves — one leaf in sixteen, at least one where ordinary memory
          remains — as `.contiguousReserve` and assigns only lower leaves to the
          ordinary class (`tessera/build/tarwin-kernel/Sources/TarwinKernel/MemoryStage.swift`,
          `bootContiguousReserveLeafCount` in `BuddySet.swift`). The sizing and
          class separation are covered by
          `bootReserveSizingKeepsOrdinaryMemoryAndServesContiguousAllocation`.
          **Gap that remains:** no production kernel path yet calls
          `allocateContiguous`, so the reserve exists at boot but no linked
          device or heap operation consumes it.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "19158-19176")

        DocMarkdown(#"""
        §14.2 ("Virtual address ranges given to a zone are never reused by another
          zone"): small zones only ever gain slabs (`HeapZone.swift` `provision`;
          no slab is returned or re-typed), and a retired large-object range is
          reused only for the same complete type id (`BuddySet.swift`
          `LargeObjectAllocator`). Covered by
          `smallZonesNeverChangeTypeAndNeverDrainOnExhaustion` and
          `perCPUBuddyReserveAndLargeGuardedAllocations`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "19177-19183")

        DocMarkdown(#"""
        §14.1, §14.5: the object table's pointer index and the job ledger cost
          the load factor however many objects and jobs have been freed (MM-185).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "19184-19185")

        DocMarkdown(#"""
        Re-read at 2443. §14.1: all ten entry points exist by name
          (`AllocatorEntries.swift:331` to `:590`: `allocate`, `allocateCounted`,
          `allocateUnique`, `reallocate`, `free`, `retain`, `release`, `weakNew`,
          `weakLoad`, `weakRelease`). §14.4 contiguous reserve `BuddySet.swift:5`,
          `:297`. §14.5 charging: every live allocation carries a job charge
          (`AllocatorEntries.swift:85`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "19186-19191")

        DocMarkdown(#"""
        §14.5 ("jetsam (section 13.10) runs in its own kernel thread"): the
          thread's body is `MemoryPressureService.run`
          (`tarwin-mm/Sources/TarwinMM/PressureThread.swift`, MM-190), which
          reclaims first and terminates only at or below the critical threshold;
          tested in `tests/TarwinMMTests/PressureThreadTests.swift`. Over the
          kernel's memory space the thread is `KernelMemoryPressure.run`
          (`tarwin-mm/memory-kernel/Sources/TarwinMemoryKernel/KernelMemoryPressure.swift`,
          MM-224): it conforms to `MemoryPressureMachine` over
          `KernelMemorySpace.reclaimStep` and the composition's free-frame count,
          keeps the victim index from the bands and footprints the task layer
          states, and sleeps on a wake count; tested in
          `tarwin-mm/memory-kernel/Tests/TarwinMemoryKernelTests/PressureTests.swift`.
          **Gap:** no linked image creates the thread: nothing outside the tests
          conforms to `MemoryPressureHost` (event delivery, process termination,
          the panic), and nothing calls `kick` when free memory crosses a
          threshold or a period elapses.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "10")
            .docAttribute("audit-node-source-lines", "19192-19207")

        DocMarkdown(#"""
        **Gap, §14.1** ("The Swift kernel profile's allocation operations lower to
          these entry points"): the linked image is compiled with `-no-allocations`
          (Overall 1), so no Swift allocation in it reaches these entries yet.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "11")
            .docAttribute("audit-node-source-lines", "19208-19210")

        DocMarkdown(#"""
        Re-read at 2501. §14.1 "`type` … never zero": a zero type identifier is
          refused (`AllocatorEntries.swift:251`). §14.3: zero fill stated at
          `AllocatorEntries.swift:330`; on MTE a tag is drawn per allocation and
          the policy is never replaced by quarantine (`HeapZone.swift:139`,
          `:443`), retag on free `AllocatorStructure.swift:197`. §14.4: above
          64 KiB (size or alignment) an allocation takes an individually guarded
          mapping (`AllocatorEntries.swift:302`). The whole surface conforms to
          kcore's `KernelAllocator` (`KernelAllocator.swift:108`,
          `kcore/Sources/KCore/Allocator.swift:37`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "12")
            .docAttribute("audit-node-source-lines", "19211-19219")

        DocMarkdown(#"""
        §14.5 ("`Sleepable` allocations wait for reclamation"): the wait is
          `allocate(in:machine:attempt:)` and `allocateWaitingForReclamation`
          (`tarwin-mm/Sources/TarwinMM/PressureThread.swift`, MM-190, MM-045): an
          `anyContext` allocation is one attempt, a `sleepable` one waits on the
          pressure thread through `ReclamationTickets` and is retried when memory
          was freed. `KernelHeapHandle.allocate(size:alignment:type:flags:waitingOn:)`
          (`tarwin-mm/Sources/TarwinMM/KernelHeap.swift`, MM-216) is the entry
          that does so over the heap; covered by
          `kernelHeapSleepableAllocationWaitsForReclamationAndAnyContextDoesNot`.
          `KernelReclamationWait` (MM-224) is the `ReclamationWaitMachine` over
          the kernel's pressure thread (`PressureTests`,
          `testASleepableAllocationWaitsUntilReclamationFreesMemory`). **Gap:**
          no linked kernel makes one, so none sleeps in it; a page fault that
          finds no free frame does not wait through it either.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "13")
            .docAttribute("audit-node-source-lines", "19220-19233")

        DocMarkdown(#"""
        §14 as a whole, the heap a kernel starts (MM-215, MM-216):
          `KernelHeapShape` divides one extent into the allocator's tables and
          storage for 4 KiB or 16 KiB pages, `KernelHeap` is the allocator behind
          an interrupt-masking lock, and `KernelHeapHandle` is the kcore
          `KernelAllocator` over it (`KernelHeap.swift`). Destruction of a counted
          or unique object runs outside the lock, so a destructor releases what
          its object owned (`kernelHeapDestructorsReleaseWhatTheirObjectOwned`),
          and an object being destroyed cannot be retained, freed again or loaded
          through a weak reference
          (`kernelHeapObjectBeingDestroyedCannotBeRevived`). §14.3 ("freed memory
          is held in a quarantine before reuse"): `advanceQuarantine()` is the
          step, and freed memory is not served again before two of them
          (`kernelHeapHoldsFreedMemoryUntilTheQuarantineAdvancesTwice`). kcore's
          `KernelVector` grows and is destroyed through the handle
          (`kernelHeapBacksKCoreCollections`). At scale: 200,000 live objects in
          1,500 zones of a 64 MiB heap, with allocation cost flat from the first
          40,000 to the last
          (`kernelHeapScaleHundredsOfThousandsOfObjectsAcrossManyZones`; 16 to
          19 µs each in a debug build on a loaded machine), and four threads
          sharing one heap (`kernelHeapIsSharedByProcessors`). **Gaps:** the
          linked kernel (`tessera/build/tarwin-kernel`) does not construct a
          `KernelHeap` yet, nor call `advanceQuarantine` from a timer; every
          entry takes the one lock, so the per-CPU caches save zone work but not
          contention; the record tables cost about as much memory as the small
          storage they describe at the default sizing (MM-216).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "14")
            .docAttribute("audit-node-source-lines", "19234-19258")

        DocMarkdown(#"""
        Read against its sources at 7724 (tests not run here); it
            stands, with one finding.
            **Gap, §14.4 ("Allocations above 64 KiB take whole pages with
            guard pages on either side"):** under `KernelHeap` the guard
            pages are a bookkeeping model, not unmapped pages. `KernelHeap`'s
            initializer requires its whole extent "mapped read-write for its
            whole length" (`tarwin-mm/Sources/TarwinMM/KernelHeap.swift:161`);
            `KernelHeapShape` gives large allocations a quarter of the extent,
            "each takes its payload and a guard page on either side" (`:42`),
            and the large-object code says of them "Every non-payload byte is
            guard space in this logical model ... The architecture layer owns
            actual unmapping, while zeroing here lets validation detect any
            nonzero write" (`BuddySet.swift:669`). `KernelAllocatorEnvironment`
            (`KernelAllocator.swift:63`) has three callbacks (CPU, job,
            destructor) and none through which a page is unmapped or mapped,
            so no composition can make a guard page fault: a write past a
            large allocation lands in mapped memory and is found, if at all,
            at the next validation. This narrows "an allocation takes an
            individually guarded mapping" in the entry above to the logical
            model. The section's "the allocator traps on use-after-free"
            (quarantine and tags) is not affected.
            Since MM-218 the allocator has that callback: `LargeMappingPlatform`
            (`tarwin-mm/Sources/TarwinMM/BuddySet.swift`; `largeMapping:` of
            `KernelHeap` and `TarwinKernelAllocator`) is the composition's
            mapping of the large range, and with it only live payloads are
            reachable: the range is withdrawn at construction, a payload is
            exposed when allocated and withdrawn when freed, so guard pages,
            alignment slack and freed payloads fault at the access, and
            `advanceQuarantine` settles withdrawals on the other processors.
            Tests `tarwin-mm/tests/TarwinMMTests/LargeGuardTests.swift`: the
            reachable pages equal the live payloads through 400 random steps at
            either page size, and `kernelHeapGuardPagesAndFreedLargePayloadsFault`
            drives a `KernelHeap` with the host's page protection and takes the
            fault one byte before and after a payload and on a freed one.
            Since MM-219 `TarwinMMPorts` supplies the three functions on each
            architecture (`tarwin-mm/ports/Sources/TarwinMMPorts/KernelLargeRange*.swift`):
            the leaf's valid or present bit is flipped in place, aarch64
            invalidates by broadcast inside `withdraw`, x64 and rv64 invalidate
            locally and `settle` carries the pending extent to the other
            processors. Probes `tarwin-mm/ports/tests/LargeRangeProbe/run.sh`
            (aarch64), `LargeRangeProbeX64/run.sh` and `LargeRangeProbeRv64/run.sh`
            run the allocator with the kernel's tables in force under QEMU and
            take the translation or page fault on guard pages and freed
            payloads, including pages the processor had just translated.
            **Gap that remains:** no composition passes these platforms, and
            no carrier that reaches other processors exists; the probes run on
            one processor. (Corrected at 9032: this sentence, landed at 9011
            from a base of 8984, said "the linked kernel starts no heap
            (IM-017)". Since 8870 it starts one, with its large region mapped
            whole and none of these three functions called; see the entry of
            9032 at the end of this section.)
            `retain`, `release` and `weakLoad` (`KernelHeap.swift:296`, `:303`,
            `:318`) take the same one lock as allocation (`locked`, `:219`),
            so every reference-count change of a heap object on any CPU is
            serialized with every allocation; MM-216 states the lock, not
            this consequence.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "15")
            .docAttribute("audit-node-source-lines", "19259-19314")

        DocMarkdown(#"""
        At 2604 (IM-017, landed at 2604), §14.4 ("the page allocator is a buddy
          allocator with per-CPU page lists; contiguous allocations come from
          reserved regions sized at boot"): the linked
          kernel now constructs the page allocator. Its memory stage validates
          the TBIB memory map, refuses a usable entry that overlaps the image,
          the TBIB, the map or the boot set, carves the usable extents into
          arenas and assigns each to a `PerCPUBuddySet`
          (`tessera/build/tarwin-kernel/Sources/TarwinKernel/MemoryStage.swift:107`,
          `:213`, `:222`); the frames of the placed stacks and of the page tables
          beyond the image's pool come from it (IM-018, IM-019). **Gaps:**
          (1) every arena is assigned `use: .ordinary` (`:222`), so no region is
          reserved for contiguous allocations at boot; IM-017 defers it "until a
          composed device needs one", which the sentence does not allow for a
          kernel that is to serve DMA and large pages. (2) The set is built for
          one processor (`composedProcessorCount`, `:45`), so "per-CPU page
          lists" has one list. (3) Only the page allocator is started: the typed
          heap of §14.1 to §14.3 is not, and the image is still compiled with
          `-no-allocations`, so the §14.1 gap above stands.
          The file's header and IM-017's rationale cite "§13.2" for the page
          allocator; §13.2 is "Large pages", and the allocator is §14.4. The
          citation is in files this audit does not own.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "16")
            .docAttribute("audit-node-source-lines", "19316-19336")

        DocMarkdown(#"""
        Re-read at 2904, caller by caller. The citations above were rechecked
          and stand (`AllocatorEntries.swift:331` to `:590`,
          `KernelAllocator.swift:108`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "17")
            .docAttribute("audit-node-source-lines", "19338-19340")

        DocMarkdown(#"""
        **Gap, §14.1** ("The Swift kernel profile's allocation operations
            lower to these entry points"): nothing joins the compiler's side to
            the entries. An Embedded Swift module that allocates emits calls to
            `posix_memalign`, `free`, `swift_allocObject`, `swift_retain` and
            `swift_release`. `posix_memalign` is defined in six places in the
            tree: the boot loader's payload, which answers out of memory
            (`tarboot/soc/Runtime.swift:51`), the conformance guest
            (`conformance/guest/Sources/GuestRuntime/CRuntime.swift:89`) and four
            test or probe runtimes (`tarboot/tests/FirmwareProbe/Memory.swift:72`,
            `tarwin-hv/tests/VMXMachine/Runtime.swift:27`,
            `tarwin-update/tests/SoftRebootProbe/Common.swift:246`,
            `drivers/virtio/tests/GuestController/Heap.swift:11`). None is over
            the entries of `tarwin-mm` (how each backs its memory was not
            read).
            `TarwinKernelAllocator` is constructed by `KernelHeap`
            (`tarwin-mm/Sources/TarwinMM/KernelHeap.swift`, MM-216) and by one
            test fixture; `KernelHeap` itself is constructed only by tests so far.
            The two generic containers written against kcore's `KernelAllocator`
            (`kcore/Sources/KCore/Vector.swift`, `HashMap.swift`) are named by no
            kernel source outside kcore. So the entries still have no caller in a
            linked kernel: not the compiler's lowering, not a kernel package.
            The kernel is compiled without implicit allocations
            (`tarwin-mm/tests/check-kernel-profile.sh`), so its packages reach the
            entries by calling them through a `KernelHeapHandle`, not through a
            lowering of `swift_allocObject`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "18")
            .docAttribute("audit-node-source-lines", "19341-19365")

        DocMarkdown(#"""
        **Gap, §14.1** ("`type` is the build's 64-bit type identifier of the
            allocated Swift type"): no build step produces one. No source of
            `tessera/build/tarwin-kernel` or of a build script names a type
            identifier; the values exist only as the arguments tests pass. The
            refusal of zero (`AllocatorEntries.swift:251`) is all that holds the
            clause.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "19")
            .docAttribute("audit-node-source-lines", "19366-19371")

        DocMarkdown(#"""
        **Gap, §14.3** ("On CPUs with MTE, the kernel heap is tagged with
            random tags, retagged on free, and checked synchronously"): in the
            mode `synchronousMTE` the heap draws a tag per slot, keeps it in the
            slab's metadata (`HeapZone.swift:415` `writeTag`) and puts it in bits
            56 to 59 of the pointer it returns (`AllocatorStructure.swift:181`
            `HeapTags.tag`, which its comment calls the "logical form of the
            hardware memory-tag operations"). Nothing in the heap stores the
            tag on the memory: the platform value it takes for tagging,
            `MemoryTagEntropy` (`HeapZone.swift:58`), draws a tag and does not
            store one. The comparison `HeapTags.check` runs when a pointer comes
            back to `free` or `reallocate` (`HeapZone.swift:487`, `:509`, `:581`;
            `BuddySet.swift:662`), so a stale pointer is caught when it is freed
            again, not when it is used. The instructions that would make the
            check a processor's exist in `tarwin-arch-aarch64`
            (`armMTEStoreTagGranule`, `armMTEZeroMemoryAndTag`,
            `armMTEWriteKernelTagCheckMode`, `armMTEWriteRandomTagState`;
            `MemoryTagging.swift:454`, `:464`, `:369`, `:393`) and no source or
            test outside that file calls any of the four. A kernel built from
            these parts on an MTE processor would hand out tagged pointers to
            untagged memory with kernel tag checking off; with it on, every such
            access would fault. The quarantine half of the sentence ("elsewhere
            freed memory is held in a quarantine") is the entry above and stands.
            Since MM-200 the heap stores the tag on the memory: `MemoryTagPlatform`
            (`tarwin-mm/Sources/TarwinMM/HeapZone.swift`, the former
            `MemoryTagEntropy`) has `store` beside `draw`, a tagged heap is refused
            without it, a slot's or large payload's first tag is stored before a
            pointer to it exists and its next one inside `free`, and no allocation
            gets the match-all tag of its untagged address
            (`HeapTags.allocationTag`, `AllocatorStructure.swift`). Tests
            `tarwin-mm/tests/TarwinMMTests/HeapMemoryTagTests.swift` decide each
            access against the stored tags. Since MM-201 `tarwin-mm/ports`
            (`TarwinMMPorts`, `Sources/TarwinMMPorts/HeapTagsAarch64.swift`) is
            that platform over the aarch64 operations: `armHeapTagPlatform()`
            draws with IRG and stores with STG, and
            `armStartKernelHeapTagging(machineWideFeatures:seed:)` seeds the
            generator and turns synchronous kernel tag checking on.
            `tarwin-mm/ports/tests/TaggedHeapProbe/run.sh` runs `HeapArena` and
            `LargeObjectAllocator` at EL2 on QEMU's virt machine with `mte=on`:
            live pointers reach their objects, and a freed pointer, a pointer
            with another tag and one object's pointer into its neighbour each
            take a synchronous tag check fault (ESR_EL2 checked); the probe fails
            when the store is removed. **Gap that remains:** the linked kernel
            (`tessera/build/tarwin-kernel`) does not start a heap at all (IM-017),
            so nothing calls these two functions outside the probe; the
            conformance guest runs with the MMU off and cannot enforce tags.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "20")
            .docAttribute("audit-node-source-lines", "19372-19416")

        DocMarkdown(#"""
        §14.2, §14.4, §14.5: no change. The page allocator is still the only
            part a linked kernel starts (IM-017), for one processor and with no
            contiguous reserve.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "21")
            .docAttribute("audit-node-source-lines", "19417-19419")

        DocMarkdown(#"""
        At 6174 the section was re-read clause by clause, caller by caller
          (last re-read at 2904). Read; `check-allocator-guest.sh` was started and
          had built no image after 25 minutes queued behind other agents'
          compiles, so the on-target cases below are read, not run, this round.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "22")
            .docAttribute("audit-node-source-lines", "19421-19424")

        DocMarkdown(#"""
        Line numbers moved. The entries are `AllocatorEntries.swift:376`
            to `:757` (`allocate` `:376`/`:439`, `allocateCounted`
            `:391`/`:454`, `allocateUnique` `:406`/`:470`, `free`
            `:530`/`:560`, `retain` `:592`, `release` `:608`/`:645`, `weakNew`
            `:684`, `weakLoad` `:699`, `weakRelease` `:710`, `reallocate`
            `:730`/`:757`); a zero type, a zero job, a zero size or a charge
            the ledger refuses fails the allocation (`:276`);
            `TarwinKernelAllocator` is `KernelAllocator.swift:127` and its
            kcore protocol entries are `:307` to `:548`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "23")
            .docAttribute("audit-node-source-lines", "19425-19433")

        DocMarkdown(#"""
        §14.1 "`type` is the build's 64-bit type identifier of the
            allocated Swift type, never zero": unchanged. No build step
            produces a type identifier; every identifier in the tree is a
            constant a test or a guest case writes.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "24")
            .docAttribute("audit-node-source-lines", "19434-19437")

        DocMarkdown(#"""
        §14.1, callers: unchanged. `TarwinKernelAllocator(` is constructed
            by `tarwin-mm/tests/TarwinMMTests/KernelAllocatorInterfaceTests.swift:63`
            and by nothing else; the linked kernel is compiled with
            `-no-allocations` (`tessera/build/tarwin-kernel/build-kernel.sh:104`),
            so no kernel object in it is allocated through §14 at all.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "25")
            .docAttribute("audit-node-source-lines", "19438-19442")

        DocMarkdown(#"""
        §14.2 "zones keyed by size class and type bucket": the complete
            type identifier is the bucket key (`HeapZone.swift:438`, `:446`),
            so two types never share a zone. Now also observed on target:
            `allocator.type-isolation`
            (`conformance/guest/Sources/GuestCases/Allocator.swift:64`) builds
            a `HeapArena` in guest memory on aarch64, x64 and rv64. This entry
            did not cite the three on-target cases (`allocator.type-isolation`,
            `allocator.zero-tag-quarantine` `:198`, `allocator.failure` `:333`,
            registered at `:413` to `:415`, run by
            `conformance/check-allocator-guest.sh`); section 34's entry did.
            They exercise `HeapArena`, the mechanism below the entries, in a
            guest image; they are not the linked kernel allocating.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "26")
            .docAttribute("audit-node-source-lines", "19443-19454")

        DocMarkdown(#"""
        §14.3 "On CPUs with MTE ... checked synchronously": unchanged. The
            guest case states its own limit (`Allocator.swift`, header: no QEMU
            machine of the suite enforces memory tags, so a tagged pointer is
            never dereferenced; the case is the tag platform and compares the
            tag stored on the memory with the tag in the pointer). A
            synchronous tag check fault has therefore been observed on no
            machine. `armHeapTagPlatform` and `armStartKernelHeapTagging` are
            still called by the probe only.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "27")
            .docAttribute("audit-node-source-lines", "19455-19462")

        DocMarkdown(#"""
        §14.4 "per-CPU page lists; contiguous allocations come from
            reserved regions sized at boot": the first half is superseded by
            MM-237 above — the linked memory stage now assigns the
            highest-address leaf suffix `.contiguousReserve` — while the use
            gap remains because nothing in the linked kernel calls
            `allocateContiguous`. "larger than 64 KiB are
            mapped individually with guard pages": `AllocatorEntries.swift:337`
            (size or alignment above 65536), observed on target by
            `allocator.failure`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "28")
            .docAttribute("audit-node-source-lines", "19463-19471")

        DocMarkdown(#"""
        §14.5 "`Sleepable` allocations wait for reclamation":
            `ReclamationWaitMachine` (`PressureThread.swift:109`) still has no
            conformer outside tests, so no sleepable allocation waits anywhere
            but in a host test. "jetsam (section 13.10) runs in its own kernel
            thread": the statement above that `MemoryPressureService.run`
            "runs in host tests only" is narrowed: `MemoryPressureMachine`
            (`:157`) now has a guest conformer
            (`conformance/guest/Sources/GuestCases/MemoryFaultEntry.swift:789`,
            case `memory.purge-jetsam`) and the hosted kernel services pressure
            (section 13's entry). The linked kernel still creates no such
            thread.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "29")
            .docAttribute("audit-node-source-lines", "19472-19482")

        DocMarkdown(#"""
        §14.5 "Kernel memory is charged to the job on whose behalf it is
            allocated": the job comes from the environment's `currentJob`
            (`KernelAllocator.swift:101`) and a zero job fails the allocation
            (`:248` to `:249`; `AllocatorEntries.swift:276`). The specification
            does not say which job an allocation made on no job's behalf is
            charged to (an interrupt handler's, a kernel thread's, one made
            before the root job exists), and no row of `decisions.md` chooses.
            With the implementation as it is, such an allocation fails. See
            open question 39.
            Since MM-220 it is charged to the kernel's root job:
            `KernelAllocatorEnvironment.kernelJob` and `chargedJob()`
            (`tarwin-mm/Sources/TarwinMM/KernelAllocator.swift`) take the root
            job's koid for an allocation whose job provider answers zero (boot,
            an interrupt handler, a kernel thread serving no process), and
            `JobMemoryLedger` (`AllocatorStructure.swift`) keeps that job's
            record outside its hashed part, so the charge cannot fail for want
            of a slot. Tests `kernelHeapChargesTheKernelsOwnJobWhenItActsForNone`
            (`tarwin-mm/tests/TarwinMMTests/KernelHeapTests.swift`) and the two
            `jobChargeLedger…KernelJob…` tests of `AllocatorIndexTests.swift`.
            **Gap that remains:** no composition starts a heap (IM-017), so
            none passes a `kernelJob` or a provider that answers zero in an
            interrupt handler.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "30")
            .docAttribute("audit-node-source-lines", "19483-19504")

        DocMarkdown(#"""
        Folded at 9032 (IM-033 to IM-035, the change of 8870; read, the
          image neither built nor booted here; the header of this round says why). **The
          linked kernel starts a kernel heap.** Every sentence above of the
          form "the linked kernel starts no heap", "does not construct a
          `KernelHeap`" or "`TarwinKernelAllocator(` is constructed by ... the
          tests and by nothing else" is of before 8870.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "31")
            .docAttribute("audit-node-source-lines", "19506-19511")

        DocMarkdown(#"""
        `establishKernelHeap` (`tessera/build/tarwin-kernel/Sources/TarwinKernel/HeapStage.swift:117`), called by the
            startup thread (`Scheduler.swift:379`), gives `tarwin-mm`'s
            `TarwinKernelAllocator` fixed backing at the start of the
            separately randomized allocator range (§13.14, §7.6): the allocator's
            records, a small-object arena and a large-object region, each
            between unmapped guard pages, on frames from the page allocator
            (IM-033). Sizes come from the machine's usable memory, so these regions are sized at boot,
            as §14.4 has it for the contiguous reserves.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "32")
            .docAttribute("audit-node-source-lines", "19512-19519")

        DocMarkdown(#"""
        §14.3 ("freed memory is held in a quarantine before reuse"): one
            kernel thread owns the interval (`heapQuarantineThread`, `:258`;
            created at `Scheduler.swift:381`): it freezes what was freed into
            a batch, sleeps, and releases the batch; with nothing freed it
            sleeps without a deadline and a free wakes it
            (`withKernelAllocator(freeing:)`, `:221`). The interval is the
            composition's (IM-034); the specification gives none.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "33")
            .docAttribute("audit-node-source-lines", "19520-19526")

        DocMarkdown(#"""
        §14.5 ("`Sleepable` allocations wait for reclamation"):
            `kernelAllocate` (`:245`) tries once for `anyContext`; a sleepable
            request sleeps one interval and tries again, twice, then fails.
            This is the first sleepable allocation that waits outside a host
            test. What it waits for is the quarantine only: page reclamation
            and jetsam (§13.10) are not composed, and `ReclamationWaitMachine`
            still has no conformer in the image.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "34")
            .docAttribute("audit-node-source-lines", "19527-19533")

        DocMarkdown(#"""
        §14.1: the `descriptor` argument of `allocateCounted` and
            `allocateUnique` is the address of a `KernelTypeDescriptor` in the
            image (`:32`), one C-convention destroy function or none (IM-035).
            §14.5 ("charged to the job on whose behalf it is allocated"):
            every allocation is charged to job 1, "the kernel's own", while no
            job exists (`kernelOwnJob`, `:40`). That is a recorded choice for
            open question 39, which is updated.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "35")
            .docAttribute("audit-node-source-lines", "19534-19540")

        DocMarkdown(#"""
        `kernelHeapBehaves` (`:328`, called at `Scheduler.swift:386`; a
            failure stops the boot) checks on the machine at every boot: zero
            fill, distinct memory, small and large placement, destruction
            exactly once, a weak load after destruction, no immediate reuse
            and an exact charge. `boot-check.sh` is written to pass on
            the `heap` stage.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "36")
            .docAttribute("audit-node-source-lines", "19541-19546")

        DocMarkdown(#"""
        **Gaps that stand.** (1) §14.1 "The Swift kernel profile's
            allocation operations lower to these entry points": every module is still
            compiled with `-no-allocations`
            (`tessera/build/tarwin-kernel/build-kernel.sh:118`), so the only
            allocations in the image are the startup check's; no kernel object
            is allocated through the heap, and the type identifiers the check
            uses are constants "in no build's type table" (`:291`). (2) §14.3 "On CPUs with MTE, the kernel heap is tagged with
            random tags": tagging is not composed
            (`heapTagDraw` and `heapTagStore` stop the kernel if reached,
            `:103`, `:105`). (3) §14.4 "allocations larger than 64 KiB are mapped
            individually with guard pages": the large region is mapped whole
            and guard pages are zeroed canaries inside it (the README says so,
            citing MM-044); the architecture ports MM-219 landed at 9011
            (`KernelLargeRange*.swift`) are not called by `HeapStage.swift`.
            (4) One processor, and every entry runs with its interrupts
            masked; no per-CPU cache serves a second processor and no
            contiguous reserve is assigned. The status stays Partial.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "37")
            .docAttribute("audit-node-source-lines", "19547-19563")

        DocMarkdown(#"""
        Read at 9418: the sentences above on MM-220 (written by the change
          of 9305) were compared with their sources. The mechanism is as
          written (`kernelJob`, `KernelAllocator.swift:74`; `chargedJob`,
          `:120`). **One sentence is corrected:** "no composition starts a
          heap (IM-017), so none passes a `kernelJob`" was already out of date
          when it landed, since the linked kernel starts a heap (the entry of
          9032 below it). What holds at 9418: the linked kernel constructs its
          `KernelAllocatorEnvironment` without a `kernelJob`
          (`tessera/build/tarwin-kernel/Sources/TarwinKernel/HeapStage.swift:207`),
          and its job provider never answers zero (it answers `kernelOwnJob`
          for every allocation, `:86`; IM-035). So MM-220's rule is exercised
          by `tarwin-mm`'s tests only, and the linked kernel reaches the same
          outcome by a second, separate choice; the two agree on the job (the
          kernel's own) and differ in where it is said. Open question 39 stays
          resolved.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "38")
            .docAttribute("audit-node-source-lines", "19564-19578")

        DocMarkdown(#"""
        Folded at 12537 (IM-044, the change of 12471; read, no image run),
          §14.3 ("On CPUs with MTE, the kernel heap is tagged with random tags")
          with §5.1 and §6.7. The statement above that "tagging is not composed"
          is out of date for the linked aarch64 kernel's sources. The startup
          thread now starts secondary processors before the heap
          (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Scheduler.swift:688`
          to `:695`); `archPrepareMemoryTagging` waits for every online
          processor's feature evidence, intersects it, draws one nonzero IRG seed
          per processor from a separate boot-entropy stream, enables MTE by a
          remote call on every processor and only then permits heap establishment
          (`ArchAarch64.swift:788` to `:900`). `establishKernelHeap` passes
          `armHeapTagPlatform()` and the machine-wide tag policy when that gate is
          set and maps the backing with tagged normal-memory leaves
          (`HeapStage.swift:184` to `:220`). **Gaps:** this is read from the
          sources, not executed in an image or on an MTE machine; x64 and rv64
          still have no feature intersection and no tagging because the clause is
          aarch64-specific there; the quarantine, guard-page and per-CPU-cache
          composition gaps of §14.4 are unaffected. Status unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "39")
            .docAttribute("audit-node-source-lines", "19580-19597")

        DocMarkdown(#"""
        Folded at 12654 (the change of 12632; read, no image run), the IM-044
          composition evidence above. `drawHeapTagSeeds` now retries until every
          processor's seed is both nonzero and distinct (up to eight draws,
          erasing the entropy stream on refusal), and `archServeMemoryTagging`
          writes and reads back TCR2_EL2 when the translation configuration has
          one before validating the rest of the tagged controls
          (`tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchAarch64.swift:788`
          to `:904`). This removes two activation-evidence holes in the source:
          duplicate seeds are no longer accepted as independent per-CPU random
          tags, and a control that failed to take is a boot/integrity refusal
          rather than silent divergence. **Gaps:** still no booted image or MTE
          machine execution here, and no evidence for physical hardware beyond
          QEMU probes.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "40")
            .docAttribute("audit-node-source-lines", "19599-19611")
    }
}
