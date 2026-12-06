import DocKit

/// Conceptual documentation for rv64 stage-one translation, cache policy and
/// exact page-table ownership.
@DocPage(title: "rv64 translation and memory ownership", path: "tarwin/arch/rv64/translation")
enum TarwinArchRv64Translation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        The rv64 translation surface builds Sv48 or Sv57 page tables before publication and then treats the finished root as immutable architecture evidence. Construction is deliberately separate from activation: while private, table pages are zeroed backing owned by the builder; after activation, the SATP value and immutable entries are the only hardware-visible contract. This separation lets insertion be all-or-nothing without exposing a partially built root to the MMU.
        """#)

        DocText(#"""
        The implementation supports ordinary 4 KiB mappings, architectural 2 MiB and 1 GiB leaves, Svnapot 64 KiB translations, kernel-half template sharing, direct maps, shadow-stack pages and the transition identity map used while the kernel moves between firmware and final translation. Every encoding starts access and dirty state deliberately: ordinary user leaves begin with A/D clear so memory management can account for first use, while architecture-specific objects such as shadow pages use the exact nonstandard permission form required by Zicfiss.
        """#)

        DocText("Canonical split").docHeading(1).tocID("canonical-split")

        DocText(#"""
        Tarwin uses the canonical low half for user mappings and the contiguous canonical upper half for kernel mappings. The boundary is mode-dependent: Sv48 and Sv57 sign-extend different bit widths, and an address valid under one mode is not automatically canonical under the other. The package therefore carries the mode through address validation rather than treating a UInt64 bit pattern as universally meaningful.
        """#)

        DocText(#"""
        User mappings never include the null guard and never cross into the kernel half. Kernel mappings never depend on low-half entries. Finished user roots import the kernel top half by copying the frozen kernel template's upper-half top-level entries. Copying is intentional: the user root shares the immutable kernel tables while retaining ownership of its own lower-half private backing. A root with no user mapping, or one that has not imported the kernel half, cannot finish.
        """#)

        DocText("All-or-nothing insertion").docHeading(1).tocID("all-or-nothing")

        DocText(#"""
        Insertion preflights both structural availability and backing affordability before writing any leaf. It counts each missing intermediate table exactly once, including shared prefixes across a multi-page run. Only after that proof does the builder allocate table pages in address order and publish leaves. If a range overlaps an existing translation, is noncanonical, crosses an ownership boundary or cannot fit in its backing, the root is unchanged.
        """#)

        DocText(#"""
        Direct-map insertion is more restrictive than a sequence of independent mappings. Physical and virtual addresses must agree at the large-leaf boundaries that make efficient coverage possible, the physical range must not overlap the table backing and enough backing must exist for the worst intermediate-table shape. The algorithm uses 2 MiB leaves up to a 1 GiB boundary, architectural 1 GiB leaves through the middle and 2 MiB leaves for the tail. This is not merely an optimization: fewer distinct table dependencies reduce the failure surface during early memory bring-up.
        """#)

        DocText("NAPOT and large leaves").docHeading(1).tocID("napot-large-leaves")

        DocText(#"""
        RISC-V has no page-size bit. A non-final entry is a large leaf because it has a nonzero read/write/execute permission encoding at that level. The implementation validates physical alignment for the level and rejects write-plus-execute encodings before a leaf can be created. Svnapot is different: the architecture defines a naturally aligned 64 KiB translation as sixteen replicated final-level entries with N set and the low physical-page-number bits carrying the architectural pattern. Replicating all sixteen entries is required because a walker may select any entry in the group.
        """#)

        DocText(#"""
        The tests therefore treat NAPOT as behavior, not as one magic constant. They construct aligned and misaligned runs, verify every replicated slot, verify that partial groups are absent and verify that insertion failure leaves no prefix visible. Parity tests cover both Sv48 and Sv57 so depth-specific index arithmetic cannot pass in one mode by accident.
        """#)

        DocText("Cache policy").docHeading(1).tocID("cache-policy")

        DocText(#"""
        Svpbmt encodes memory attributes in the leaf's PBMT bits. Write-back RAM uses the physical memory attribute, while write-combining and uncached mappings use the non-cacheable override because the architecture provides no separate write-combining encoding; the weaker ordering of non-cacheable memory is the merger tolerance write combining needs. Device memory uses the strongly ordered override. A leaf matches a cache policy only when it is valid and carries exactly the override that policy requires.
        """#)

        DocText(#"""
        Zicbom cache maintenance is range-exact. The package computes which 64-byte architectural blocks a byte span touches, refuses overflowing spans and emits clean, flush or invalidate operations only for touched blocks. Whole-block zeroing through Zicboz has a separate validity rule because zeroing a partial block would destroy bytes outside the caller's ownership. QEMU probes execute both forms so host span arithmetic is tied to real instruction behavior.
        """#)

        DocText("Accessed and dirty evidence").docHeading(1).tocID("access-dirty")

        DocText(#"""
        Svade and Svadu are one architectural state machine with two implementations. When accessed state is missing, or dirty state is missing on a write, Svade raises the access's page fault and software makes the exact A/D transition; when Svadu is implemented and firmware has enabled ADUE, the walker performs the same transition atomically and the access completes. Tarwin therefore models the leaf transition once and keeps the feature evidence separate from the firmware enable bit. A writable Svadu bit never proves hardware updating is active, and a nonzero ADUE bit without Svadu is malformed evidence rather than a newly invented feature.
        """#)

        DocText(#"""
        Dirty tracking is publication policy layered on those bits. A dirty-tracked writable user leaf starts with A set, D clear and Tarwin's low RSW ownership marker set. That marker is essential: after an ordinary untracked writable leaf has been read, it is architecturally indistinguishable from a tracked writable-clean leaf (both are W=1/A=1/D=0). The architecture reserves RSW for supervisor software and requires the walker to ignore it, so the bit distinguishes memory-manager ownership without changing translation behavior. Reads complete without accounting work; the first write is observed exactly once, by fault under Svade or by walker update under enabled Svadu. After the memory manager consumes write evidence it clears only D and invalidates through the ordinary live-edit sequence. Clearing A is separately aging evidence, and dirty state is never extrapolated across a large-leaf split or retroactively erased by re-publication. Because a large leaf can have the same architectural bits as a validly aligned base leaf, the memory manager must retain the level at which it published the translation; depth is ownership metadata, not something the leaf encoding can recover.
        """#)

        DocText(#"""
        Permission is checked before accounting. A write to a read-only leaf, a read of non-readable memory and a fetch of non-executable memory remain permission faults even if A or D is clear. The access-dirty transition helper refuses them, so fault repair cannot widen rights. Device memory, executable memory, global leaves and Zicfiss shadow-stack pages are outside dirty data ownership even though their entries architecturally carry A/D bits. Sealing a writable page read-only clears W but preserves D, because revoking writes must not erase evidence that writeback is still owed. Once a sealed leaf is clean, a separate release transition removes the RSW ownership marker without touching the translation.
        """#)

        DocText("Invalidation").docHeading(1).tocID("invalidation")

        DocText(#"""
        Svinval gives precise invalidation operations for leaf and table updates, and Svvptc changes when a memory write to a page-table entry is already coherent with subsequent hardware walks. The architecture surface separates these cases instead of always paying for the broadest fence or assuming coherence that only newer hardware provides. Shootdown composition decides the target set and completion discipline; this package supplies the exact local invalidation semantics those operations need.
        """#)

        DocText(#"""
        Stage-two invalidation follows the same rule in the hypervisor surface. Host and guest physical address spaces have different ownership and fence operands, and an operation correct for one is not evidence for the other. The stage-two probe exists because encodings alone cannot prove that the invalidation affects a subsequent guest walk.
        """#)

        DocText("Transition and direct maps").docHeading(1).tocID("transition-direct")

        DocText(#"""
        Early boot has a dangerous interval in which firmware translation, the final kernel translation and the instructions currently executing must overlap in a controlled way. The transition root therefore has exact identity leaves for the executing physical span, kernel-half leaves for the final image and no user half. It finishes only when both sides exist. SATP publication then carries the selected Sv48 or Sv57 mode and the physical root in the architecturally required fields.
        """#)

        DocText(#"""
        The direct map is never a license to write through every physical address. It is architecture evidence for memory composition, which owns the physical-memory allocator and decides which regions may be accessed. The architecture package's job is narrower and stricter: produce a canonical, non-overlapping, correctly cached translation shape and prove it can be constructed without partial publication.
        """#)

        DocText("Test and probe contract").docHeading(1).tocID("test-probe-contract")

        DocText(#"""
        Portable tests cover index extraction, canonical-address boundaries, leaf encodings, PBMT matching, accessed/dirty publication and transitions, missing-table preflight arithmetic, insertion refusal, replicated NAPOT behavior, direct-map splitting and SATP encoding. Live probes cover translation activation, written-instruction republishing, cache maintenance, cache zeroing and invalidation. When adding a translation feature, land both sides together whenever real walker or cache behavior is involved; a correct integer encoding alone is not sufficient evidence of memory behavior.
        """#)
    }
}
