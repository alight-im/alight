import DocKit

/// Specification audit for §13, Virtual memory. Status: Mechanism.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 18264–19129.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§13 Virtual memory — Mechanism", path: "tarwin/spec-audit/foundation/13-virtual-memory")
enum SpecAudit13VirtualMemory {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Mechanism")
            .docAttribute("audit-status", "mechanism")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs. A parent bullet continuation that resumes after nested rows is a separate unlisted node whose zero-based parent level is carried in `audit-continuation-level` metadata; its minimum continuation indentation is structural and removed, while every other continuation indentation remains exact. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 18264–19129. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "18264-19129")
            .docAttribute("audit-source-sha256", "656eeeb4ca3eb5d47f6300046d6860ec9456dd68623dad7e0cbeb4349470b82c")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Folded at 17358 (the change of 17358; read, not run), §13.6. The memory-
          pressure thread now invokes the owner-aware recompression executor rather
          than only the pool-side maintenance shape. An aging epoch starts one bounded
          quantum of at most 32 complete LZ4-to-zstd owner conversions; when that
          quantum fills without exhausting cold candidates, the next pressure step
          continues the maintenance without waiting for another epoch. Conversion
          failure stops the batch because owner-aware selection has no cursor past a
          still-compressed failure, exact attempted/recompressed/failed evidence is
          returned, footprint changes are republished, and continuation state is held
          outside the memory lock rather than spinning inside it. Host mechanism and
          scale evidence only; no linked-kernel pressure loop ran. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "18266-18276")

        DocMarkdown(#"""
        Folded at 16204 (the changes of 16165 and 16192; read, not run), §13.8 and
          §13.11. `HostedMemoryTagging` joins tarwin-mm's tag rules to the hosted
          machine's tagged memory: CPU-generated tags for heap storage, granule
          validation before user copies, process-class synchronous/asymmetric/off
          policy and fail-closed checked kernel access. Clean-file reclamation gains
          a bounded batch executor whose cost is produced evictions, with distinct
          exhausted-candidate and blocked outcomes rather than rescans of the same
          rotating class. Both are host mechanisms; native tagged memory and target
          reclamation evidence remain open. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "18278-18286")

        DocMarkdown(#"""
        Folded at 16161 (the changes of 15938, 15981, 15984, 16052, 16128, 16140 and
          16146; read, not run), §13.6, §13.10 and §13.11. Protection-change revocation
          now uses exact write/execute consumer counts; publication proof validation,
          permission proof and ranged teardown compose the memory owner/director
          boundary more exactly. Reclamation execution now inherits underproduction
          down a serialized ladder (RC-023), compresses a bounded coldest-first batch
          with translations revoked before copying and tags preserved (RC-024), and
          ages resident plus compressed state atomically enough for later ladder
          decisions (RC-025). Recompression batches are owner-aware, and loader-memory
          composition uses validated linkage when installing process images. Hosted
          memory-catalog keys and power-cycle evidence exercise part of the boundary.
          Host scale tests only; no linked kernel pressure thread or page-table
          composition completed end to end. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "18288-18300")

        DocMarkdown(#"""
        Folded at 15783 (the change of 15723, RC-020; read, not run),
          §13.6. Compressed-pool victim evacuation is now a bounded pass:
          `executeCompactionPass` attempts at most 32 blocks, chooses only from
          the victim byte shard's occupant list, records attempted identities
          in fixed inline storage so a refusal is not retried in the same pass,
          preserves compressed identity while reporting bytes moved, and leaves
          `compactionWorkRemains` true when budget or refusal evidence remains
          (`tarwin-mm/reclaim/Sources/TarwinMMReclaim/CompactorExecution.swift`).
          Host tests only; no kernel reclaim policy invokes the pass. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "18302-18311")

        DocMarkdown(#"""
        Folded at 15783 (the change of 15746, RC-021 and RC-022; read, not
          run), §13.7. Swap write-out now has two bounded batch forms.
          `executeSwapBatch` walks coldest-first at most 32 candidate blocks;
          because publication never removes the compressed source, every
          selected candidate becomes the scan cursor, a ledger or backing write
          failure stops the batch, and fixed inline reports carry the
          source/publication pairs, reference cardinality and ciphertext totals
          needed for owner retargeting. `executeObjectSwapBatch` batches the
          memory manager's complete compressed-to-swap conversion instead: a
          successful conversion naturally advances candidate selection, while
          a failed conversion stops the batch because immediate retry would
          select the same block. Scale evidence covers unrelated compressed
          memory. Host tests only; no linked-kernel reclaim loop. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "18313-18326")

        DocMarkdown(#"""
        Folded at 15783 (the change of 15771, MM-244; read, not run),
          §13.5. A fault that will publish backing classified as `none`,
          `pagerRead` or `pagerWriteUpgrade` now takes handoff-ledger admission
          in `VirtFaultDirector.begin` before backing I/O may leave the memory
          owner's serialization, and publication validates that admission's
          generation. The admission is an epoch proof rather than a consumer:
          it converts into exactly one consumer in the serialized publication
          step and is withdrawn on failure, retry or cancellation. If compression,
          swap, eviction or destruction closes the backing epoch while I/O is in
          flight, publication is refused and the access retries as a fresh fault
          instead of mapping storage the object no longer owns; replacement-producing
          operations admit only once their replacement identity is known
          (`tarwin-mm/virt/Sources/TarwinMMVirt/VirtFaultDirector.swift`,
          `VirtHandoffLedger.swift`). Host tests only. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "18328-18341")

        DocMarkdown(#"""
        Folded at 15710 (the changes of 15632, 15669 and 15694; read, not
          run), §13.5 and §13.10. Address-space or device-binding teardown now
          cancels in-flight virt faults by consumer before dropping live
          translations (the MM-242 decision, whose decisions.md row is among
          those lost on main — this round's header;
          `tarwin-mm/virt/Sources/TarwinMMVirt/VirtFaultDirector.swift`,
          `VirtShareIndex.swift`). Backing operations split into offered and
          started states, so an offer that never started reserves nothing.
          Compressed-segment compaction now works across shards
          (`tarwin-mm/Sources/TarwinMM/CompressedSegment.swift`). Host tests
          only; the fault director remains uncomposed into the linked kernel.
          No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "18344-18355")

        DocMarkdown(#"""
        Folded at 15604 (the change of 15593, MM-240 and MM-241; read, not
          run), §13.3 and §13.5. The virtual-memory fault director now carries
          a nonzero mapping epoch per transaction: backing completion must
          present the current epoch before a publish step is returned, and a
          changed epoch ends the fault in retry — the backing operation's real
          handoff completes and remains releaseable, but no translation is
          reserved or published into a mapping that was unmapped, protected or
          replaced while the I/O was outstanding
          (`tarwin-mm/virt/Sources/TarwinMMVirt/VirtFaultDirector.swift:381` to
          `:388`). Translation publication and `finishPublication` are one
          serialized critical section with unmap/protect teardown, which is
          what makes the generation proof sufficient. MM-241 divides backing
          mutations into storage handoffs (copy-on-write, private-file copy,
          compression, swap-out, decommit, destruction, purge — the old backing
          epoch closes) and authority-only mutations (a shared-file write
          upgrade or a cache-policy change reopens the same backing epoch and
          never makes its lease releaseable; write upgrades revoke only
          writable consumers, cache-policy changes every consumer). Host tests
          only; the fault director is still uncomposed into the linked kernel.
          No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "18357-18376")

        DocMarkdown(#"""
        Folded at 15526 (the changes of 15433, 15483, 15504, 15450 and 15496;
          read, not run), §13.3, §13.8 and §13.10. The new `tarwin-mm/virt`
          package is the virtual-memory fault coordinator: a fixed transaction
          table (`tarwin-mm/virt/Sources/TarwinMMVirt/VirtFaultDirector.swift:13`)
          carries each CPU or device fault through revocation, backing I/O and
          publication without allocating closure state, the exact fault
          classification preserved across backing I/O leaving and re-entering
          the serialized memory owner, with reverse-index and backing-ledger
          capacity proved before publication. 15483 deepens the publication and
          backing evidence and 15504 validates the architecture-specific fault
          shapes against the same plans. In `tarwin-mm` itself the §13.10.3
          reclamation order gains clean file-cache eviction as an explicit rung
          (`tarwin-mm/Sources/TarwinMM/Pressure.swift:223` to `:235`), and 15496
          adds compactor execution — recompression passes bounded at 32
          replacements
          (`tarwin-mm/reclaim/Sources/TarwinMMReclaim/CompactorExecution.swift:32`)
          — with the swap-transfer mechanism and reclaim scale benchmarks. Host
          tests only; nothing of it is called from the linked kernel. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "18378-18396")

        DocMarkdown(#"""
        Folded at 15365 (the change of 15293, RC-014 to RC-016; read, not
          run), §13.8 to §13.10. `executePlan` is the single ordering/bounding
          point for a reclamation pass: ladder order is never rearranged, each
          mechanism is asked for exactly its assignment, overreported production
          is counted only up to that assignment, and the pass stops at its goal
          rather than compressing or swapping memory for nothing
          (`tarwin-mm/reclaim/Sources/TarwinMMReclaim/PlanExecutor.swift:1` to
          `:55`). The same file fixes the volatile sweep's pinned-page bound and
          colder-first/frozen-first compression ordering. It remains uncomposed:
          no pressure thread calls the executor outside tests. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "10")
            .docAttribute("audit-node-source-lines", "18398-18407")

        DocMarkdown(#"""
        Folded at 15225 (the changes of 15138 and 15177, RC-001 to RC-013;
          read, not run), §13.6 to §13.10. `tarwin-mm/reclaim` now has the policy
          half of pressure reclamation: the four-rung ladder (volatile purgeable,
          clean unified-cache file pages, cold anonymous compression, encrypted
          swap of coldest compressed segments) with swap excluded where §13.7
          forbids it (`tarwin-mm/reclaim/Sources/TarwinMMReclaim/ReclaimLadder.swift:14`
          to `:80`), machine-scaled warning/critical/target watermarks (`:83`
          to `:153`), pass planning and the rule that jetsam follows only when
          free memory is critical and every rung is empty. Aging now follows
          tarwin-mm's actual direction — access saturates at 255 and epochs halve,
          so coldness is a low age — with compression at age 15 or below and
          zstd/swap candidacy at 3 or below (`AgingPolicy.swift:13` to `:68`),
          while a frozen process relaxes only the resident compression threshold
          (`:81` to `:110`). The compressed-pool directory owns best-fit placement,
          utilization victims, fixed-stride encrypted-swap geometry and bounded
          compactor budgets. **Composition gap:** nothing outside
          `tarwin-mm/reclaim` references these types at this sequence; no pressure
          thread, memory manager or linked kernel executes the ladder. **Decision
          defect:** central RC-004 still states the superseded age-4/age-7 and
          half-threshold rule; see §38. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "11")
            .docAttribute("audit-node-source-lines", "18410-18429")

        DocMarkdown(#"""
        Folded at 14781 (the change of 14724, AA-083; filtered host tests run
          here, 2 passed), §13.3's cache-policy operation with §19.3. The aarch64
          MAIR encoding now distinguishes the four object policies by AttrIndx
          while giving uncached ordinary RAM normal non-cacheable memory rather
          than device memory; write-combining uses the same architected type
          because AArch64 has no weaker merger-tolerant normal type
          (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/StageOne.swift:3` to
          `:29`). The object fault resolution carries the live policy rather than
          a mapping-time snapshot (`tarwin-mm/Sources/TarwinMM/MemoryObject.swift:3400`
          to `:3403`), and publication passes it to the architecture leaf
          (`UserTranslations.swift:125` to `:128`). This is package mechanism, not
          target evidence: no linked kernel/memory composition boots it here, and
          the aarch64 kernel composition defect of section 6 remains independently
          open. Section 19 has the device-register half. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "12")
            .docAttribute("audit-node-source-lines", "18432-18445")

        DocMarkdown(#"""
        Folded at 13568 (the change of 13392, MM-232; `SharedVirtualTests` run
          here, 7 passed), §13.12. `KernelMemorySpace` now owns the memory
          composition's shared-virtual-addressing bindings
          (`tarwin-mm/memory-kernel/Sources/TarwinMemoryKernel/KernelMemorySpace.swift:932`,
          `:951`, `:976`): it binds a process address space to a device PASID,
          services a device page request under the memory lock exactly as a CPU
          fault (including decompression, swap-in and copy-on-write), propagates
          compression, swap, copy-on-write, decommit, protect and unmap revocations
          to every bound device's translations, and invalidates whole bindings at
          address-space teardown. A device invalidation refusal fails the revocation
          and keeps the page resident. **Gap unchanged in composition:** the device
          layer's PASID admission still does not bind a device to this space outside
          tests, so no driver or linked kernel reaches the path. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "13")
            .docAttribute("audit-node-source-lines", "18447-18459")

        DocMarkdown(#"""
        Since MM-221 a native composition exists for Memory objects and the
          Memory calls: `TarwinMemoryKernel` (`tarwin-mm/memory-kernel`).
          `KernelMemoryContext` conforms to `MemoryCallContext` over
          `KernelCallContext`, `KernelMemoryCalls` is the `CallProvider` a kernel
          registers, and `KernelMemorySpace` holds the object headers, the table
          of address spaces and the index of which address spaces map an object,
          behind one sleeping memory lock. Tests
          `tarwin-mm/memory-kernel/Tests/TarwinMemoryKernelTests/MemorySpaceTests.swift`
          (objects through handles of two processes, last close, a mapping
          outliving its handle, resize refused under another process's mapping,
          an ended process's address space, stale address-space names, the
          entitlement and entropy boundaries, four threads against the lock) and
          `MemorySpaceBenchmarkTests.swift`; `check-embedded.sh` compiles it
          without allocations for the three targets. **Gaps:** no image links it
          (`tessera/build/tarwin-kernel` has no `MemoryCallMachine`); no machine
          supplies file backing, the pressure thread or reclamation waits
          through it; one lock serializes every Memory call and every fault.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "14")
            .docAttribute("audit-node-source-lines", "18461-18477")

        DocMarkdown(#"""
        Since MM-222 that composition publishes, settles and revokes user
          translations: `KernelMemorySpace.pageFault` resolves a fault under the
          memory lock and publishes through `KernelAddressTranslations`
          (`KernelTranslationSpace` over `UserTranslations`, one table memory
          per address-space slot); unmap, protect, decommit, snapshots, a
          copy-on-write frame replacement (write fault, `Memory.write`, device
          pin), reclamation and teardown revoke
          through it, in every address space that maps the object. Tests
          `tarwin-mm/memory-kernel/Tests/TarwinMemoryKernelTests/TranslationTests.swift`
          and two benchmarks in `MemorySpaceBenchmarkTests.swift`. **Gaps:** no
          machine entry calls `pageFault` (no image links the composition); no driver
          package pins through `KernelMemorySpace.pinObject` yet (they pin
          through `MemoryComposition.pinObject`, which revokes nothing).
          The pressure thread calls
          `KernelMemorySpace.reclaimStep` since MM-224 (`KernelMemoryPressure`).
          Large-page publication through this composition is tested since this
          request: `TranslationTests.testACompletedExtentPublishesOneLargeTranslation`
          faults a 2 MiB aligned extent in page by page over a format with a depth-1
          large leaf, sees no page merged before the extent is complete, the one
          large translation afterwards, stores through it read back through the
          object's handle at either end, and an unmap of one interior page splitting
          it back into base pages.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "15")
            .docAttribute("audit-node-source-lines", "18478-18499")

        DocMarkdown(#"""
        Corrected at 2524 (TW-032): §13.3 and §25.4 now state that creating a
          `Contiguous` object and setting a cache policy require `tessera.driver`
          and fail with `NotEntitled` without it. That is what
          `tarwin-mm/Sources/TarwinMM/MemoryCalls.swift:1074` and `:1776` do
          (MM-068), and what 16-libtessera.md requires of `Memory.create` and
          `Memory.setCachePolicy`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "16")
            .docAttribute("audit-node-source-lines", "18500-18505")

        DocMarkdown(#"""
        §13.1: address-space identifiers across `tarwin-mm` and the arch packages.
          §13.2: `tarwin-mm/Sources/TarwinMM/LargePages.swift`. §13.3:
          `MemoryObject.swift:5`. §13.6: LZ4 and zstd recompression
          (`MemoryBackingProviders.swift:3`, `Zstd.swift`). §13.7: `Swap.swift:224`.
          §13.8: purgeable state in `MemoryCalls.swift`. §13.10: `Pressure.swift:14`,
          `:93`. §13.11: `AllocatorStructure.swift:159`. §13.12:
          `SharedVirtualMemory.swift:4`. §13.13: `Footprint.swift`. §13.14:
          `KernelAddressSpace.swift:4`.
          §13.9: entropy by region `AddressSpace.swift:1583`, slide `:1511`.
          The image region these 28 bits must fit was corrected by TW-030; see
          Appendix A; `userRegion` follows it (MM-192).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "17")
            .docAttribute("audit-node-source-lines", "18507-18517")

        DocMarkdown(#"""
        §13.5: the fault entry is `UserAddressSpace.handlePageFault`
          (`tarwin-mm/Sources/TarwinMM/PageFaultEntry.swift`, decision MM-186); it
          classifies guard, permission, tag and kernel-origin faults and returns the
          translation to publish or the exception to deliver.
          A kernel-address fault is attributed to a kernel stack's guard, shadow or
          retired extent by `KernelStackTable.diagnoseFault`
          (`tarwin-mm/Sources/TarwinMM/KernelStacks.swift`, MM-187).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "18")
            .docAttribute("audit-node-source-lines", "18518-18524")

        DocMarkdown(#"""
        §13.2 ("use large pages transparently when a mapping is aligned and fully
          populated"): the fault entry tells the frame pool which extent a page
          belongs to and the pool places its frame so the finished extent is
          aligned and consecutive (`MemoryObject.swift` "Ordinary frame pool",
          `PageFaultEntry.swift` `largePagePlacement`, MM-188). Covered by
          `faultsIntoAFragmentedPoolStillCompleteALargePage` on all three ISAs.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "19")
            .docAttribute("audit-node-source-lines", "18525-18530")

        DocMarkdown(#"""
        The seven Memory suite keys (`memory.cow`, `.file`, `.compression-swap`,
          `.purge-jetsam`, `.large-pages`, `.tags`, `.sva`) run on the aarch64, x64
          and rv64 QEMU machines (`conformance/check-memory-guest.sh`).
          `conformance/guest/Sources/GuestCases/Memory.swift` drives the
          memory-object space operation by operation; `MemoryFaultEntry.swift`
          drives the same keys through an address space, `handlePageFault`, the
          reclamation step and the device page-request path at each instruction
          set's page size. They call the package on the machine without address
          translation, so they are not evidence for the installed translation, the
          hardware tag fault or an IOMMU.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "20")
            .docAttribute("audit-node-source-lines", "18531-18540")

        DocMarkdown(#"""
        aarch64 has the decoding (AA-053): `armMemoryFault`
          (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/MemoryFault.swift`) turns
          an abort's ESR, FAR and return address into address, access, origin and
          cause with `PageFault`'s raw values, and refuses the aborts that are not
          page faults; `tests/TarwinArchAarch64Tests/MemoryFaultTests.swift`.
          x64 and rv64 have the same since this request (AX-054, AR-063):
          `x64MemoryFault`
          (`tarwin-arch-x64/Sources/TarwinArchX64/MemoryFault.swift`) from the
          #PF error code and CR2, and `rvMemoryFault`
          (`tarwin-arch-rv64/Sources/TarwinArchRv64/MemoryFault.swift`) from
          scause, stval and the leaf the caller's walk found, which is where rv64
          learns whether the translation was missing or refused the access and
          whether a store access fault is a Zicfiss rule violation; hosted tests
          `MemoryFaultTests.swift` in each package. Neither has run on a machine.
          Gap: no trap handler calls any of the three, and then
          `handlePageFault` or the stack diagnosis in a running kernel: the linked
          kernel has no user address space and its exception dispatch halts.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "21")
            .docAttribute("audit-node-source-lines", "18541-18557")

        DocMarkdown(#"""
        The step after the fault entry exists since this request (MM-208 to
          MM-211): `UserTranslations`
          (`tarwin-mm/Sources/TarwinMM/UserTranslations.swift`) owns an address
          space's `UserPageTable` and its record of large translations. `settle`
          takes a `PageFaultOutcome`, publishes the resolved page with the frame
          `MemoryObjectSpace.translationFrame` names, merges the extent a proof
          covers, and answers what the trap does next; `remove`, `revokeWrite` and
          `revoke(_:of:pageRange:…)` take translations away by address range or by
          object pages, the last through every mapping and every shared slice of
          the frames (`forEachFrameSharer`, `UserAddressSpace.forEachMapping(of:…)`).
          `reclaimStep` asks a `PageTranslationRevoke` before it compresses a page
          or discards a volatile object, and passes over what is refused. Hosted
          tests `tests/TarwinMMTests/UserTranslationsTests.swift`, over a plain
          format and dictionary-backed tables. Gap: no composition constructs a
          `UserTranslations` over an architecture's format and table memory, so
          the system calls' `revokeCallerTranslations` and
          `revokeWritableTranslations` and the pressure thread's reclaim step still
          reach no table, and nothing has run on a machine with translation on.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "22")
            .docAttribute("audit-node-source-lines", "18558-18575")

        DocMarkdown(#"""
        Re-read at 2443, clause by clause. Present in `tarwin-mm/Sources/TarwinMM`:
          §13.1 widths including LPA2, LA57 and Sv57 `AddressSpace.swift:16`, `:37`;
          §13.2 every size in the table as `LargePageKind` `AddressSpace.swift:1518`,
          promotion and split `LargePages.swift` (`promote`, `splitIntersecting`);
          §13.3 the six kinds `MemoryObject.swift:5` and every listed operation
          (`read`, `write`, `pin`, `resize`, `commit` in `MemoryObject.swift`;
          `setCachePolicy`, seal and purgeable state in `MemoryCalls.swift`,
          since 2635 `tarwin-mm/calls/Sources/TarwinMMCalls/MemoryCalls.swift`);
          §13.4 rule 3 reservations `AddressSpace.swift:800`; §13.5 read-ahead
          `FaultPolicy.swift:66` (`readAheadPages`), with QoS context forwarded
          through the native fault entry `KernelMemorySpace.swift:829` since
          MM-234; §13.6 the two codecs chosen by
          path `FaultPolicy.swift:104`, `CompressedSegment.swift:5`, tags as part of
          the compressed frame `FaultPolicy.swift:107`; §13.7 device classes
          `Swap.swift:1` and the per-boot key `Swap.swift:74`; §13.10 bands, levels,
          victim order, `FootprintLimit` and the panic for a system-critical victim
          `Pressure.swift:15`, `:77`, `:91`, `:106`, `:248`; §13.11 modes
          `MemoryTags.swift:11` (`userTagCheckMode`),
          `tarwin-arch-aarch64/Sources/TarwinArchAarch64/MemoryTagging.swift:9`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "23")
            .docAttribute("audit-node-source-lines", "18576-18594")

        DocMarkdown(#"""
        §13.4 rule 1 as corrected at 2443 (TW-026): a Write and Execute request
          returns `NotEntitled` for every caller, `MemoryCalls.swift:1390`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "24")
            .docAttribute("audit-node-source-lines", "18595-18596")

        DocMarkdown(#"""
        §13.10 rule 2 ("The kernel signals pressure levels `Warning` and
          `Critical` to processes through LibTessera, starting with the lowest
          bands"): `MemoryPressureService.step`
          (`tarwin-mm/Sources/TarwinMM/PressureThread.swift`, decision MM-190)
          signals each change of level lowest band first through
          `MemoryPressureMachine.deliver`; LibTessera decodes the event
          (`libtessera/Sources/LibTesseraNative/SystemChannel.swift:17`, `:113`).
          **Gap:** nothing conforms to `MemoryPressureMachine` outside the tests,
          so no kernel source writes the event to a process's System channel.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "25")
            .docAttribute("audit-node-source-lines", "18597-18605")

        DocMarkdown(#"""
        §13.7 ("written to an encrypted swap file on TRFS"): `Swap.swift` encrypts
          and tracks slots; `trfs/Sources/TRFS/SwapFile.swift` places a slot in the
          reserved extent of a TRFS file and moves its bytes (`TrfsSwapStore`,
          `trfsSwapOut`, `trfsSwapIn`; decision ST-055), tested on the host in
          `trfs/tests/TRFSTests/SwapFile.swift` and on a virtio-blk disk in a guest
          (`trfs/tests/BlockGuest`, ST-056). **Gap:** no kernel composition opens
          the swap file at boot or calls these from the reclaim path.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "26")
            .docAttribute("audit-node-source-lines", "18606-18612")

        DocMarkdown(#"""
        Re-read at 2541, clause by clause, looking for the caller of each rule
          outside the tests and the conformance guest. Read from the sources; not
          run. Present and unchanged: §13.2 the nine sizes and the promotion
          predicate `AddressSpace.swift:1537`, `:1565`; §13.3 "`MmioRange` and
          firmware tables only" `MemoryObject.swift:1694`, `:1722`; §13.4 rule 2
          guards `MemoryCalls.swift:1417`, `:1418`; §13.7 the three device classes
          that swap `Swap.swift:13`; §13.8 "reports whether they survived"
          `MemoryCalls.swift:1758`; §13.14 code page tables read-only after boot
          `KernelAddressSpace.swift:264` (`finishBoot`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "27")
            .docAttribute("audit-node-source-lines", "18613-18621")

        DocMarkdown(#"""
        §13.9 and §13.4 ("Stacks 30", "Heap regions (allocator spans) 30";
          LibTessera's `Memory.map` and `Memory.reserve` take a `hint`): the
          kernel draws (TW-034, MM-191, which supersedes MM-002 and MM-057 on
          this point and agrees with LT-022). With `hint` 0 and no `Fixed`,
          `placeDynamically` (`MemoryCalls.swift:1361`) takes 64 bits from
          `MemoryCallContext.drawPlacementEntropy` (`:98`), reduces them with
          `randomSlide` to the 30 bits of the row and places at the first gap at
          or above that point of the region `2^43` to `2^46`, wrapping once to the
          start of the region and never leaving it; a nonzero `hint` is the floor
          as before. Tests: `tests/TarwinMMTests/MemoryCallTests.swift`,
          `testPlacementWithoutAnAddressFollowsTheKernelDraw`,
          `testPlacementWrapsToTheStartOfTheRegionWhenTheRestIsTaken`.
          **Gap:** the protocol's default returns no draw and the call then fails
          with `OutOfMemory` (30), so each kernel composition has to supply the
          generator. The test kernel LibTessera runs against does
          (`libtessera/Tests/LibTesseraNativeTests/MemoryKernelTests.swift`,
          `aMappingAndAReservationWithoutAnAddressArePlacedByTheKernel`: LibTessera's
          default `hint` reaches the kernel's handlers and is placed).
          `HostedMemoryCallContext`
          (`tessera/build/tarwin-hosted/Sources/TarwindKernel/MemoryObjects.swift:131`)
          does not implement `drawPlacementEntropy`; the native conformer
          (`KernelMemoryContext`, MM-221) takes the draw from its
          `MemoryCallMachine`, which no image implements yet; against the hosted kernel LibTessera's
          default `hint` 0 and `Thread.spawn` still fail.
          Images have their own draw (`ImagePlacementSpace`, Appendix A). The GPU
          row (24 bits) is drawn by `GpuAddressReservations.reserve`
          (`tarwin-gpu/Sources/TarwinGPU/AddressReservation.swift`, GP-048) inside
          the Appendix A.2 reservation; tests
          `tarwin-gpu/tests/TarwinGPUTests/AddressReservation.swift`, and on the
          three QEMU machines in the guest case `gpu.address-spaces`. **Gap:** no
          kernel composition or driver route calls it yet, so no address space on a
          target sits at a drawn position.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "28")
            .docAttribute("audit-node-source-lines", "18622-18653")

        DocMarkdown(#"""
        §13.2 ("the direct map uses 32 MiB blocks, and 64 GiB blocks where
          FEAT_LPA2 is in use"): `kernelDirectMapBlockLength(.aarch64)` is 32 MiB
          and 64 GiB only with `aarch64LPA2`, and `validKernelDirectMapBlocks`
          accepts the two side by side only with it
          (`KernelAddressSpace.swift:290`, `:346`, MM-193), which agrees with the
          32 MiB level-two blocks the architecture package maps
          (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/UserTranslation.swift:640`,
          AA-020, AA-043). **Gap:** the linked kernel maps "the largest leaves its
          alignment allows", 16 KiB pages and 32 MiB blocks mixed
          (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Bootstrap.swift:184`,
          `ArchAarch64.swift:9`), and does not call the validator, which has no
          caller. The architecture package programs FEAT_LPA2
          (`ArmEL2TranslationConfiguration(format: .bits52)`,
          `ArmKernelTranslation.insertDirectMap64GiB`, AA-059, run on QEMU by
          `tarwin-arch-aarch64/tests/LPA2TranslationProbe/run.sh`), but the linked
          kernel always asks for the 48-bit format, so the 64 GiB half of the row
          and the kernel range "2^52 with FEAT_LPA2" of §13.1
          (`AddressSpace.swift:39`, `kernelAddressWidth`) are installed by no
          composition.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "29")
            .docAttribute("audit-node-source-lines", "18654-18672")

        DocMarkdown(#"""
        §13.1 aarch64: the translation control fixes both halves at 48 bits
          (T0SZ and T1SZ 16, `EL2Control.swift`, AA-020), and with the FEAT_LPA2
          format widens the kernel half alone to 52 bits (T1SZ 12, AA-059), which is what "4
          levels with the 16 KiB granule" is; the 2^47 of the table is enforced as
          the range user mappings may take (`validUserAddressWidth`
          `AddressSpace.swift:19`, `userRegion`). Consistent.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "30")
            .docAttribute("audit-node-source-lines", "18673-18678")

        DocMarkdown(#"""
        **Gap, §13.11 ("synchronous for system processes, drivers and
          development builds, asymmetric for applications", "checks tags on kernel
          accesses to user memory through the copy routines"):** the policy exists
          twice (`MemoryTags.swift:11`; `MemoryTagging.swift:39` in
          `tarwin-arch-aarch64`, which falls back to synchronous without FEAT_MTE3)
          and the register write exists (`armMTEWriteUserTagCheckMode`,
          `MemoryTagging.swift:353`), but no source outside the tests calls the
          policy or the write, and `userCopyTagsValid` (`MemoryTags.swift:24`) is
          called only by the conformance guest: the one copy primitive in a package
          source is the hosted machine's
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/UserAccess.swift`),
          which had no tags to check.
          Since 2589 the hosted machine models tagging
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/MemoryTagging.swift`,
          decision AH-032): tagged memory with per-granule tags, the synchronous
          and asymmetric user modes, `HostedUserCopy` failing a copy whose pointer
          tag differs from any granule it touches, tag save and restore in the
          packed layout, and synchronously checked kernel access (§14.3). Tested by
          `tarwin-arch-hosted/Tests/TarwinArchHostedMachineTests/MemoryTaggingTests.swift`.
          **Gap:** no source outside `tarwin-arch-hosted` uses it; tarwin-mm's tag
          policy, pagers and heap are not yet run against it.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "31")
            .docAttribute("audit-node-source-lines", "18679-18699")

        DocMarkdown(#"""
        §13.13, the memory terms: `KernelMemorySpace` keeps each address
          space's resident private and compressed bytes as a stored sum (MM-223;
          `memory-kernel/Sources/TarwinMemoryKernel/KernelMemorySpace.swift`,
          "Footprint"), read with `footprintBytes(ofAddressSpace:)` and reported
          through `MemoryCallMachine.memoryFootprintChanged` and
          `takeFootprintChanges`. Tested against the walk
          (`UserAddressSpace.processFootprint`) by `FootprintTests`.
          **Gap, §13.13 and §13.10 rule 4:** no machine implements
          `memoryFootprintChanged` outside the tests, so the sum does not yet reach
          `KernelGpuFootprints.setMemoryBytes` or the job tree, and the
          kernel-memory term has no supplier; `tarwin-loader/loader-memory` unmaps
          through `UserAddressSpace.unmapRange` directly, which the sum does not
          see. §13.10 rule 4 is enforced by `KernelMemoryPressure`
          (`memory-kernel/Sources/TarwinMemoryKernel/KernelMemoryPressure.swift`,
          MM-224): a process stated over the limit wakes the pressure thread,
          which terminates it through `enforceFootprintLimit` and records the
          `FootprintLimit` event (`PressureTests`). **Gap:** nothing outside the
          tests admits processes to it or calls `setFootprint`, and the
          per-device-class limit "set by system policy" has no source:
          `setFootprintLimit` has no caller.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "32")
            .docAttribute("audit-node-source-lines", "18700-18719")

        DocMarkdown(#"""
        §13.14 ("maps its code read-execute with BTI or IBT landing pads"),
          landed at 2550 (IM-016). Every module of the linked kernel is compiled
          with the architecture's pads
          (`tessera/build/tarwin-kernel/build-kernel.sh:41` aarch64
          `-mbranch-protection=bti`, `:51` x64 `-fcf-protection=branch` with jump
          tables off, `:60` rv64 Zicfilp), and `tarwin-image-link --landing-pads
          required` refuses an image in which a relocated pointer into the code
          does not name a pad
          (`tarwin-image/Sources/TarwinImageLink/KernelImageLinker.swift:115`,
          `:371`; the trap entry and the code boundary are excepted,
          `build-kernel.sh:232`). Enforcement: aarch64 maps every executable leaf
          of the image as a guarded page (`armKernelPage` and
          `armKernelBlock32MiB` with `.code`,
          `tarwin-arch-aarch64/Sources/TarwinArchAarch64/StageOne.swift`, AA-058);
          x64 sets `IA32_S_CET.ENDBR_EN` where CPUID reports indirect-branch
          tracking (`tarwin-arch-x64/Sources/TarwinArchX64Asm/Entry.S:606`), and
          the build refuses an image with a NOTRACK branch (`build-kernel.sh:217`).
          What remains:
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "33")
            .docAttribute("audit-node-source-lines", "18720-18737")

        DocMarkdown(#"""
        rv64 asks for its own pads but nothing checks the answer. Each hart's
            entry requests supervisor landing pads and shadow stacks through the
            SBI firmware-features extension, locked, unless firmware already
            enabled them (`tarwin-arch-rv64/Sources/TarwinArchRv64Asm/Entry.S`,
            `TARWIN_RV64_ENABLE_SUPERVISOR_CFI`; decision AR-057), and
            `rv64SupervisorControlFlowIntegrity()` observes what is enforced.
            `tarwin-arch-rv64/tests/ControlFlowProbe/run.sh` executes the request,
            the observation and both kinds of violation on QEMU 10.1 (AR-059).
            Remaining: no kernel image calls the observation, so a hart whose
            firmware has neither the extension nor the bits set still runs
            without pads; and §5.1's SBI 2.0 baseline does not contain the
            extension: open question 12.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "34")
            .docAttribute("audit-node-source-lines", "18738-18749")

        DocMarkdown(#"""
        x64 enforcement has not run: the emulator the boot check uses does
            not have CET, and `ENDBR_EN` is skipped, not refused, on a processor
            without it although §5.1 makes indirect-branch tracking in supervisor
            mode required.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "35")
            .docAttribute("audit-node-source-lines", "18750-18753")

        DocMarkdown(#"""
        The link check sees code addresses stored in data. An address formed
            relative to the program counter in hand-written assembly has no
            relocation and is not checked.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "36")
            .docAttribute("audit-node-source-lines", "18754-18756")

        DocMarkdown(#"""
        Re-read at 4824, clause by clause, caller by caller (last re-read at
          2541). Run here: `PageFaultEntryTests`, `PressureThreadTests` and
          `KernelAddressSpaceTests` of `tarwin-mm`, 27 passed; `MemoryCallTests`
          of `tarwin-mm/calls`, 54 passed. The hosted kernel
          (`tessera/build/tarwin-hosted`) targets macOS 26 and was read, not
          built. The bullets above cite the lines of the sequence they were
          written at; the memory system calls moved at 2635 to
          `tarwin-mm/calls/Sources/TarwinMMCalls/MemoryCalls.swift`, and the
          lines given here are those of 4824. Status stays Mechanism.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "37")
            .docAttribute("audit-node-source-lines", "18758-18766")

        DocMarkdown(#"""
        Who composes what. Three compositions use `tarwin-mm`. The W1
            bootstrap (`tessera/build/tarwin`) uses `ImageReservations` only
            (`Sources/TarwinW1Bootstrap/ImagePlacement.swift`). The linked
            kernel (`tessera/build/tarwin-kernel`) uses `KernelAddressLayout`
            and `KernelStackTable` in its memory stage
            (`Sources/TarwinKernel/MemoryStage.swift`) and nothing of user
            memory. The hosted kernel (`tessera/build/tarwin-hosted`) is the
            only source outside tests that conforms to `MemoryCallContext`
            (`Sources/TarwindKernel/MemoryObjects.swift:132`) and constructs
            `MemorySyncCalls` (`Calls.swift:542`, dispatched at `:631`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "38")
            .docAttribute("audit-node-source-lines", "18767-18776")

        DocMarkdown(#"""
        §13.3, §13.4 in the hosted kernel: the calls decide over records and
            change no translation. The caller's `UserAddressSpace` is a table of
            128 mapping and 32 reservation records for aarch64 with 47 bits
            (`MemoryObjects.swift:13`; its comment: "In the hosted harness no
            guest page tables exist — the task host owns real translation").
            The task's real space, `HostedAddressSpace`, is reached by copy-in
            and copy-out (`Calls.swift:43`, `:56`; `MemoryObjects.swift:164`,
            `:176`), by thread stacks and their guards
            (`HostedThreading.swift:40`, `:50`, `:97`) and by pressure; the
            only real mappings are the loader's
            (`tarwin-loader/hosted/TarwinLoaderHosted/Sources/TarwinLoaderHosted/Loader.swift:193`)
            and the stacks. **Gap:** no source applies a successful
            `Memory.map`, `protect` or `unmap` to the task's space, so §13.4's
            rules (W^X at `MemoryCalls.swift:647` and `:815`, sealed `Code` at
            `:545`) are decided and returned but a task that reads the address
            `map` returned reads nothing of the object. `Sync.wait` reads its
            word from the object's bytes through the record
            (`Calls.swift:212`), which its own comment calls "a harness
            approximation". **Gap:** `acquireFileBacking` returns nil
            (`MemoryObjects.swift:226`), so a `File` object (§13.3) cannot be
            mapped. `MemoryComposition` is built with no backing provider
            (`Kernel.swift:138`, `:145`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "39")
            .docAttribute("audit-node-source-lines", "18777-18798")

        DocMarkdown(#"""
        §13.3 entitlement in the hosted kernel: `callerEntitlements`
            (`MemoryObjects.swift:153`) returns every entitlement for a task
            whose entitlement set is nil, and `tessera.driver` only for a set
            that names it; `MemoryCalls.swift:299` and `:1032` then refuse a
            `Contiguous` object and a cache policy with error 5. A process
            launched with no entitlement set carries every bit there (its
            comment: "unrestricted kernel authority (a nil set) carries every
            bit"), so for such a process §13.3's "without it either fails with
            `NotEntitled`" does not hold; which launches leave the set nil was
            not traced here.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "40")
            .docAttribute("audit-node-source-lines", "18799-18808")

        DocMarkdown(#"""
        §13.9: `placeDynamically` (`MemoryCalls.swift:583`) takes a nonzero
            `hint` as the lowest address and, for `hint` 0, a draw of
            `requiredRandomEntropy(.heapSpan)` above
            `ordinaryMappingRegionBase` — the clause as written. The draw comes
            from `drawPlacementEntropy` (`:96`), whose default returns nil
            (`:104`). **Gap that stands, now with its consequence:** the hosted
            context does not implement it (the only implementations are in
            tests, one at
            `libtessera/Tests/LibTesseraNativeTests/MemoryKernelTests.swift:38`),
            so in the hosted kernel a `Memory.map` without `Fixed`, or a
            `Memory.reserve`, whose `hint` is 0 fails rather than being
            "placed at the first free range at or above a position the kernel
            draws". The image, stack and heap rows of §13.9's table are the
            loader's and the hosted host's; the kernel row is drawn by the
            linked kernel (`Bootstrap.swift:181`, the stream "Tarwin 1.0
            kernel startup ranges").
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "41")
            .docAttribute("audit-node-source-lines", "18809-18824")

        DocMarkdown(#"""
        §13.5: `handlePageFault`
            (`tarwin-mm/Sources/TarwinMM/PageFaultEntry.swift`) is named
            outside its file only by an observation site
            (`tarwin-trace/observe/Sources/TarwinObserveSites/KernelPathSites.swift`)
            and tests; `armMemoryFault`, `x64MemoryFault` and `rvMemoryFault`
            by tests only. **Gap that stands:** no trap handler of any
            composition calls them; on the hosted kernel XNU resolves the
            task's faults, and the linked kernel has no user memory.
            `compressionCodec` (`FaultPolicy.swift:103`) now selects the codec
            of both `CompressedSegment` store paths; `taggedFrameFaultValid`
            (`:110`) is part of the free `resolveFault` policy, but that free
            resolver still has no production caller. `readAheadPages` (`:66`)
            is called at `MemoryObject.swift:2560`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "42")
            .docAttribute("audit-node-source-lines", "18825-18837")

        DocMarkdown(#"""
        §13.6, §13.7: the hosted kernel creates no compressed page and no
            swap (`tarwin-mm/hosted/README.md`: "Tarwin delegates hosted memory
            compression to XNU"; `MemoryObjects.swift`: "the hosted harness
            wires neither compression nor swap"). §13.6's "LZ4 for pages
            compressed on the reclaim path, zstd at level 1 when the background
            compactor recompresses long-unused pages", and §13.7's swap file
            under an ephemeral key, are therefore run by no composition: `backgroundCompactionStep`, `SwapLedger`,
            `BootSwapKey`, `trfsSwapOut` and `TrfsSwapStore` have no caller
            outside tests. **Gap that stands.**
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "43")
            .docAttribute("audit-node-source-lines", "18838-18846")

        DocMarkdown(#"""
        §13.10 in the hosted kernel. `serviceMemoryPressure`
            (`tessera/build/tarwin-hosted/Sources/TarwindKernel/Pressure.swift:23`)
            collects each process's band, limit and space, signals through a
            sink (`:56`), and hands the set to `HostedJetsam.handle`
            (`tarwin-mm/hosted/TarwinMMHosted/Sources/TarwinMMHosted/Pressure.swift:102`),
            which picks the victim with `selectVictim` and never picks band 6.
            The interface mismatch recorded here at 4824 is closed by MM-226.
            The library's `HostedPressureAddressSpace` carries
            `additionalFootprint` and its `footprint` is the space's bytes plus
            that charged kernel memory
            (`tarwin-mm/hosted/TarwinMMHosted/Sources/TarwinMMHosted/Pressure.swift:34`–`:66`),
            so the constructor at `Pressure.swift:47` and the read at `:66`
            agree. `jetsamVictimOrderCountsKernelMemoryChargedToTheProcess`
            proves the victim order and event use the sum. Host pressure now
            reaches rule 2 ("to processes through LibTessera, starting with the
            lowest bands") and rule 3: `Tarwind.injectHostMemoryPressure`
            enters `noteHostPressure` (`API.swift`), the macOS
            `HostMemoryPressure` observer retained by `KernelState.start`
            enters the same seam, and the kernel worker calls
            `serviceMemoryPressure` under the kernel lock on every event-loop
            pass (`Kernel.swift`). Rule 5's "the system panics with a
            diagnostic" is `memoryPressureMisconfigured` (`:94`) behind that
            service. **Gap:** `TarwindKernel` does not compile because other
            hosted kernel conformances have fallen behind their protocols
            (recorded in this audit), so the pressure tests, including
            `testInjectedWarningIsServicedByKernelWorker`, are source that has
            not yet run. Rule 4 does run: after a system call
            `synchronizeFootprint` (`ProcessLifecycle.swift:237`) resizes the
            job tree's footprint and on refusal calls
            `HostedJetsam.enforceLimit` (`:258`) with the job's limit and band.
            `MemoryPressureMachine` and `MemoryPressureService`
            (`tarwin-mm/Sources/TarwinMM/PressureThread.swift:157`, `:228`),
            `enforceFootprintLimit` (`Pressure.swift:279`) and
            `criticalPressureAction` (`:311`) still have no caller outside
            tests.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "44")
            .docAttribute("audit-node-source-lines", "18847-18881")

        DocMarkdown(#"""
        §13.13 in the hosted kernel: the footprint is computed by the
            composition (`MemoryFootprint.swift`: `memoryObjectFootprints`
            `:29`, `exactFootprint` `:626`, `synchronizeAllFootprints` `:651`),
            adding kernel metadata of handles, threads, ports, channels,
            timers and the like to the task space's footprint. It does not
            call `processFootprint`
            (`tarwin-mm/Sources/TarwinMM/AddressSpace.swift:1537`), which
            still has no caller. **Gap:** of §13.13's "its compressed memory
            at compressed size, its GPU memory" neither is a component (no
            compressed page exists there, and no GPU term is summed); page
            tables are XNU's and are not charged.
            `synchronizeAllFootprints` recomputes every family for every
            process after a system call that mutates; its cost follows the
            number of processes and objects, not the call.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "45")
            .docAttribute("audit-node-source-lines", "18882-18895")

        DocMarkdown(#"""
        §13.11, §13.12: unchanged. `userTagCheckMode`, `userCopyTagsValid`
            (`MemoryTags.swift:11`, `:24`) and `SharedVirtualAddressingTable`
            (`SharedVirtualMemory.swift:72`) have no caller outside tests;
            `armMTEWriteUserTagCheckMode` has none at all. The hosted copy
            routines check no tag.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "46")
            .docAttribute("audit-node-source-lines", "18896-18900")

        DocMarkdown(#"""
        §13.14 in the linked kernel. Present: the direct map of every
            extent of the memory map, writable and never executable
            (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Bootstrap.swift:192`–`:207`,
            `protection: .data`); the stack, per-CPU and allocator ranges
            drawn separately (`:181`, `MemoryStage.swift`). **Gap:** "kernel
            page tables for code are made read-only after boot" has no step:
            `KernelAddressLayout.finishBoot`
            (`tarwin-mm/Sources/TarwinMM/KernelAddressSpace.swift:282`), which
            marks the table regions sealed in the layout's record, has no
            caller outside tests, and no source of `Bootstrap.swift` or the
            architecture files changes the protection of a table frame; the
            table frames lie in the direct map, which is writable.
            `validKernelDirectMapBlocks` (`:368`) and
            `kernelDirectMapBlockLength` (`:308`) still have no caller: the
            linked kernel chooses its direct-map leaves itself.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "47")
            .docAttribute("audit-node-source-lines", "18901-18915")

        DocMarkdown(#"""
        Outside §13 but found on the way:
            `tessera/build/tarwin-hosted/Sources/TarwindHostedSign/main.swift:52`
            names `/opt/homebrew/opt/openssl@3/bin/openssl` as the fallback
            behind the `OPENSSL` variable, which the repository's rule on
            hard-coded paths forbids ("A hard-coded fallback behind an
            environment variable is still a hard-coded path").
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "48")
            .docAttribute("audit-node-source-lines", "18916-18921")

        DocMarkdown(#"""
        Folded at 5259 (MM-202 to MM-205, the change of 5177; read, tests not
          run). `UserPageTable` (`tarwin-mm/Sources/TarwinMM/UserPageTable.swift:128`)
          is the translation tables of a user address space as an editor over
          two things it is given, a `TranslationFormat` (`:50`, the entry
          encodings; aarch64, x64 and rv64 ones are in
          `tarwin-mm/ports/Sources/TarwinMMPorts/TranslationFormat*.swift`) and
          a `TranslationTableMemory` (`:89`, table pages, loads, stores and
          invalidation): `publish` (`:336`), `remove` (`:503`), `revokeWrite`
          (`:515`), `promote` (`:689`), `splitLargePages` (`:774`) and `lookup`
          (`:823`). Edits are ordered break, invalidate, make (MM-203); a
          writable and executable leaf is refused and a large-page proof is
          verified against the entries before a merge (MM-205, §13.6, §13.8).
          **Gap:** it is a mechanism with no caller. No source outside its own
          file, the three formats and their tests names `UserPageTable`; the
          fault path of this section (`resolveFault`,
          `tarwin-mm/Sources/TarwinMM/AddressSpace.swift:1085`) returns its
          outcome and nothing publishes it into a table, and no
          `TranslationTableMemory` exists outside the tests, so the stores are
          not yet "the composition's, which routes them through the gated
          writer of section 25.2.1" as MM-202 intends. What the entries above say of §13.2
          to §13.5 on the hosted machine's tables is unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "49")
            .docAttribute("audit-node-source-lines", "18923-18943")

        DocMarkdown(#"""
        Folded with MM-212 to MM-214 (hosted tests and the aarch64 probe run).
          `DirectMapTableMemory`
          (`tarwin-mm/Sources/TarwinMM/DirectMapTableMemory.swift`) is a
          `TranslationTableMemory` outside the tests: table frames from a
          `TableFrameSource` (a buddy `PageArena` is one), loads and stores at
          the frame's direct-map address through a `TableEntryWriter`, and
          invalidation through a `TranslationInvalidator`, of which
          `tarwin-mm/ports/Sources/TarwinMMPorts/UserInvalidation{Aarch64,X64,Rv64}.swift`
          hold one per architecture. `tarwin-mm/ports/tests/UserTranslationsProbe/run.sh`
          boots an aarch64 image under QEMU at EL2 with translation on and runs
          a two-instruction program at EL0 in an address space made of
          `MemoryObjectSpace`, `UserAddressSpace`, `UserTranslations` over
          `Aarch64TranslationFormat` and this table memory: instruction and data
          aborts from EL0 are decoded by `armMemoryFault`, answered by
          `handlePageFault` and published; 128 touched pages merge into one
          2 MiB translation and split again when one page loses write; a
          removed page, a read-only page, a data page that is executed, an
          unmapped address, an unmapped mapping and a copy-on-write clone each
          fault as §13.2 and §13.6 say; teardown returns every table frame.
          **Gaps:** the probe is a test image, not the kernel: no source under
          `tessera/build/tarwin-kernel` constructs a `DirectMapTableMemory` or a
          `UserTranslations`, and the trap handler of the linked kernel still
          does not call `handlePageFault`. The probe's writer is
          `DirectMapEntryWriter`, a plain store; no `TableEntryWriter` over the
          gated writer of §25.2.1 exists. `X64ShootdownCarrier` and
          `RvShootdownCarrier` have no conformer outside the tests, and nothing
          has run user translations on an x64 or rv64 machine. The probe has one
          CPU, so the inner-shareable invalidation was never observed to reach
          a second one.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "50")
            .docAttribute("audit-node-source-lines", "18945-18973")

        DocMarkdown(#"""
        Folded at 8116 (MM-217, the changes of 7913 and 8086; read, probes
          not run). §13.1 gives each process a user address space and does not
          say how a root the processor also walks for kernel addresses comes to
          hold the kernel's entries. `UserPageTable.adoptKernelHalf(memory:entry:)`
          (`tarwin-mm/Sources/TarwinMM/UserPageTable.swift:856`, forwarded by
          `UserTranslations` at `UserTranslations.swift:263`) stores the entries
          the composition supplies above the user range, once, before the root
          is installed; teardown releases the root page and the user subtrees
          only. Two bare-metal probes run `UserTranslations` under a real
          translation regime: `tarwin-mm/ports/tests/UserTranslationsProbeRv64`
          (Sv48, U-mode) and `UserTranslationsProbeX64` (four levels, ring 3,
          SMEP and SMAP on), beside the aarch64 probe that was there.
          **Gaps that stand:** `adoptKernelHalf` is called by the tests and the
          two probes only; no linked kernel builds a process's root with it
          (`tessera/build/tarwin-kernel` has no call). The two new probes are in
          no entry of the host-suite registry (section 34).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "51")
            .docAttribute("audit-node-source-lines", "18975-18990")

        DocMarkdown(#"""
        Folded at 9032 (AH-066, the change of 8950; read), §13.6 ("the kernel
          compresses cold anonymous pages"), §13.7 ("the compressed pool's
          coldest segments"), §13.8 and §13.10, which rest
          on what the hardware records in the tables about a page being
          reached and stored to. `HostedTranslationTable` recorded nothing.
          Each entry now has `HostedPageMarks` (accessed, dirty;
          `tarwin-arch-hosted/Sources/TarwinArchHostedMachine/KernelTranslation.swift`):
          the walk that caches a translation marks the entry, a store through
          a translation cached before the entry was dirty walks again, and
          marks the kernel clears without invalidating are not set again by a
          CPU that still has the translation, which is the hardware property a
          reclaim path must be tested against. The kernel reads one page
          (`marks(at:)`, `:339`), sets (`setMarks`, `:348`), reads and clears a
          range into a bitmap (`collectMarks`, `:384`) and clears a large page
          (`clearMarksLarge`, `:414`). A unit made with `hardwareMarks: false`
          (`:38`) refuses and counts an access that needs a mark the entry
          lacks, the case of RVA23S64 with Svade only and of aarch64 without
          hardware management.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "52")
            .docAttribute("audit-node-source-lines", "18992-19009")

        DocMarkdown(#"""
        Not in the specification, chosen by AH-066: a large page has one
            set of marks, a split gives them to every piece and a merge takes
            the union. The specification says nothing of marks; no
            contradiction was found.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "53")
            .docAttribute("audit-node-source-lines", "19010-19013")

        DocMarkdown(#"""
        **Gap that stands.** `collectMarks`, `setMarks` and
            `clearMarksLarge` are called by no source outside
            `tarwin-arch-hosted` (searched every package): the hosted kernel's
            compression, swap and reclamation choose cold pages without
            reading these marks. It changes no status.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "54")
            .docAttribute("audit-node-source-lines", "19014-19018")

        DocMarkdown(#"""
        Read at 10241 (MM-221 and MM-222, the change of 10233, whose author
          wrote the two entries "Since MM-221" and "Since MM-222" above and
          the changed lines of this section, of section 20 and of the boundary
          table). Read against the sources, they stand:
          `tarwin-mm/memory-kernel/Sources/TarwinMemoryKernel/` holds
          `KernelMemoryContext` (`KernelMemoryContext.swift:15`),
          `KernelMemoryCalls` (`:275`), `KernelMemorySpace`
          (`KernelMemorySpace.swift:100`; `pageFault` `:524`, `reclaimStep`
          `:581`, `mappedPage` `:600`, `pinObject` `:621`),
          `KernelAddressTranslations` and `KernelTranslationSpace`
          (`KernelTranslations.swift:10`, `:82`) and `MemoryCallMachine`
          (`MemoryCallMachine.swift:8`). The gaps its author states were
          searched for and are so: no source outside the package and its tests
          names `TarwinMemoryKernel`, `KernelMemorySpace` or
          `MemoryCallMachine` (`tessera/build/tarwin-kernel` included), so
          §13.3's calls and §13.5's fault handler ("The fault handler
          resolves demand-zero pages, copy-on-write, file pages") still reach
          no process of a linked kernel through it; the three callers of `pinObject` outside
          `tarwin-mm` (`tarwin-device/device-memory/.../DmaPagePins.swift:198`,
          `tarwin-gpu/gpu-memory/.../FenceWordPins.swift:122`,
          `tarwin-ipc/ring-memory/.../PortRingPins.swift:393`) call
          `MemoryComposition`'s. The status word stands.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "55")
            .docAttribute("audit-node-source-lines", "19020-19041")

        DocMarkdown(#"""
        **Finding, citations (the rows are their writer's to correct).**
            The rows MM-221 and MM-222 of `decisions.md` cite "section 13.8"
            for the page fault ("Section 13.8 has a fault taken inside a
            Memory call's user copy reach the same mappings", "section 13.8
            names the fault's outcomes", "Section 13.8 requires a fault to
            resume only once the translation exists"). Section 13.8 of the
            specification is "Purgeable memory"; page faults are section
            13.5, and its text has neither a fault inside a user copy nor
            "resume only once the translation exists". What the rows decide
            is therefore a choice where section 13.5 is silent, which is what
            a row is for, but not a requirement the section states.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "56")
            .docAttribute("audit-node-source-lines", "19042-19052")

        DocMarkdown(#"""
        **Finding: a test of the change fails here, about every second
            run.** Run on the workspace at 10241 with `nice -n 10 swift test
            -j 2 --filter 'MemorySpaceTests|TranslationTests'` in
            `tarwin-mm/memory-kernel`, eight times: four runs passed (31
            tests: 15 and 16) and four ended the process in
            `MemorySpaceTests.testCallsOfManyThreadsAreSerialized`
            (`Tests/TarwinMemoryKernelTests/MemorySpaceTests.swift:233`, four
            threads, 2,000 rounds each) with "Precondition failed: KernelMutex
            locked recursively", once at `kcore/Sources/KCore/SleepLocks.swift:105`
            and twice at `:119` (the fourth was not read), each time under
            `KernelMemorySpace.serialized` (`KernelMemorySpace.swift:233`, the
            `mutex.lock()` of `:244`) called from `KernelMemoryCalls.invoke`
            for a `Memory.create` or a `Memory.unmap` of the test's client.
            The precondition says the mutex's word named the calling thread
            as its owner while `serialized`'s own record of the holder
            (`owner`, `:239`) did not. This is the lock decision MM-221(b)
            rests on ("its holder enters again"), and the test is the one
            its entry above cites as "four threads against the lock". **The
            cause is not established here.** Ruled out: the host's thread
            tokens (`Host.swift:24`, a counter kept in the thread's
            dictionary) are distinct and stable, shown by the same function
            in a program of four threads and 200,000 asks each. Not ruled
            out: `serialized` itself, `KernelMutex`, or the host's sleep
            boundary (`Sleepers.wait`, `Host.swift:31`, reads the lock word
            with a plain load). The machine was shared with other builds
            during the runs. MM-227 removes the divergent second ownership
            record: `serialized` now asks the mutex word itself through
            `isHeldByCurrentThread`, and acquisition preserves the waiters bit
            so a winning waiter cannot erase demand still held by another
            queued thread. The exact interleaving that first produced the
            corruption or divergence is still not proven, but the failure mode
            it depended on no longer exists. `kernelMutexAcquisitionKeepsWaiterDemandVisibleToUnlock`
            passes, and `MemorySpaceTests` (15 tests, including holder re-entry
            and the four-thread serialization test) passes after the change.
            `MemorySpaceBenchmarkTests` and `check-embedded.sh` were not run.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "57")
            .docAttribute("audit-node-source-lines", "19053-19087")

        DocMarkdown(#"""
        Folded at 11326 (MM-225, the change of 11310; read, tests not run),
          §13.6 ("zstd ... when the background compactor recompresses
          long-unused pages") with §14.5's pressure thread.
          `KernelMemoryPressure.kickAgingEpoch`
          (`tarwin-mm/memory-kernel/Sources/TarwinMemoryKernel/KernelMemoryPressure.swift:351`)
          is a second wake reason beside `kick`: each notice increments a count,
          a step consumes one, takes the memory lock once, runs
          `MemoryComposition.ageMemoryColdness` and then at most one bounded
          `backgroundCompactionStep(coldThreshold:)`, forwards the resulting
          compressed-footprint changes, and reports `maintenancePending` while
          notices remain (`:617` to `:647`). `PressureTests` proves that an
          ordinary pressure step does not age memory and that two notices are
          not coalesced away. **Gaps:** the composition's aging timer does not
          exist — nothing outside the test calls `kickAgingEpoch` — and the
          older composition gaps stand: no linked image creates the pressure
          thread, nothing outside the tests conforms to `MemoryPressureHost`
          (event delivery, termination, footprint publication and the rule 5
          panic), and no target runs compression or swap. Status unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "58")
            .docAttribute("audit-node-source-lines", "19089-19106")

        DocMarkdown(#"""
        Folded at 13130 (MM-231, the change of 13130; read, tests not run) and
          §13.12 re-read narrowly against the current source. The clause requires
          the kernel to bind the process's page tables to the device PASID and to
          service device page requests "like CPU faults, with the same
          permissions". `SharedVirtualAddressingTable.serviceFault`
          (`tarwin-mm/Sources/TarwinMM/SharedVirtualMemory.swift:327` to `:363`)
          does validate the `(device, PASID, process)` tuple and then resolve the
          fault through the same `UserAddressSpace.resolveFault` path as a CPU,
          including backing restoration from compression, swap or a file;
          `unbind` requires the caller's device-cache invalidation closure before
          the binding is removed (`:299` to `:325`). The change adds a third fixed
          index and `forEachActiveBinding` (`:377` to `:402`): every active
          `(device, PASID)` pair of one process, across devices, at the cost of
          that process's bucket chain rather than the table, precisely the input
          memory revocation needs to keep device permissions coincident with CPU
          permissions. **Gaps:** `forEachActiveBinding` has no caller outside
          `SharedVirtualMemoryTests` (searched at 13194), so no memory revocation
          path actually invalidates the device translations; `serviceFault` is
          called only by those tests and the conformance guest, not by a linked
          kernel or device composition; and no linked kernel composes shared
          virtual addressing at all. The clause remains package mechanism plus
          conformance-guest evidence, not a running kernel path. Status unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "59")
            .docAttribute("audit-node-source-lines", "19108-19129")
    }
}
