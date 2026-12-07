import DocKit

/// Conceptual architecture of Tarwin's kernel address space: the direct map,
/// separately randomized kernel regions, protected page tables and the exact
/// physical-coverage proof that must precede publication.
@DocPage(title: "Tarwin kernel address space", path: "tarwin/memory/kernel-address-space")
enum TarwinKernelAddressSpaceGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        The kernel address space is a security boundary, not a convenient flat alias of memory. Its direct map makes owned physical memory reachable without making it executable; kernel code is read-execute; stacks, per-CPU storage, allocator arenas and page-table memory occupy separately randomized regions; and boot sealing removes writable access to page-table memory after the tables have been established. The layout table is therefore authority over what a later page-table write may mean. A mapping that satisfies a hardware descriptor format but violates the layout is still invalid kernel memory.
        """#)

        DocText("Direct-map physical coverage").docHeading(1).tocID("direct-map")

        DocText(#"""
        The direct map is planned from the validated physical memory map before architecture code publishes any translation. Every aligned block that contributes at least one byte of kernel-owned or kernel-consumed memory is emitted exactly once in ascending physical order. Empty aligned blocks are absent: reserved memory, unusable memory and MMIO holes do not by themselves earn cacheable aliases, while bytes of a required kind inside a block are covered by that whole block because the architecture has no smaller direct-map form. x64 and rv64 plan one-gibibyte blocks. aarch64 plans 32 MiB blocks with the 16 KiB granule; where FEAT_LPA2 is the active translation regime, contiguous required memory that fills an aligned 64 GiB window uses that block form, while edge and sparse memory beside it remains in contributing 32 MiB blocks.
        """#)

        DocText(#"""
        Planning is a two-pass fixed-storage operation. The first pass counts the exact plan, so insufficient output storage publishes no partial prefix; the second writes the complete block inventory. Validation is the independent inverse proof. It requires valid block geometry, sorted disjoint input, complete coverage of every required memory-map byte and a contribution from every supplied block. An interior or trailing block covering no required byte is refusal evidence, never something the walker may skip. This separation lets boot composition construct the plan once and still treat the architecture's finished inventory as hostile input before publication.
        """#)

        DocText("Region authority and randomization").docHeading(1).tocID("regions")

        DocText(#"""
        Kernel region records form a fixed base-address tree. Installation proves that the whole extent is inside the architecture's kernel half and overlaps no existing region before it becomes visible. Direct-map memory is never executable. Kernel stacks, per-CPU areas and allocator ranges must carry random-slide evidence; code is executable only because it is not writable; and no executable permission is ever granted through a writable or direct-map region. The tree keeps lookup and overlap work proportional to the path to the containing predecessor rather than to provisioned boot capacity.
        """#)

        DocText(#"""
        Randomization is region-specific evidence, not a global offset. Stacks, per-CPU areas and allocator storage receive independent positions so disclosure of one kernel address does not determine the others. Layout validation does not invent entropy: it requires the composition to present the slide when the region kind demands one. Entropy width and drawing remain boot-composition evidence, while the memory layout enforces separation, nonoverlap and permission shape.
        """#)

        DocText("Protected tables and branch targets").docHeading(1).tocID("protected-tables")

        DocText(#"""
        User translation tables are memory-management metadata, but once boot finishes they are not ordinary writable kernel memory. The layout's one-time seal changes every page-table region to read-only and prevents later table regions from being installed writable. Writes then pass through the validating protected-data writer: the writer converts a table frame and entry index to exact region-local word evidence, the gate validates the hardware encoding and target page role, and only then opens its writable alias for one aligned store. Reads may continue through the non-executable direct map because reading a table cannot mutate the authority it encodes.
        """#)

        DocText(#"""
        Kernel indirect-branch metadata receives the same distinction between validation and use. The boot composition proves the landing-pad index sorted and unique once; every later branch-target query is a binary-search membership proof and is refused outright for writable memory. This keeps control-flow policy independent of table size and prevents a writable kernel byte from becoming a valid landing pad merely because an attacker can control its value.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence")

        DocText(#"""
        The memory package owns portable layout, planning and validation evidence. Architecture packages own the descriptor encodings, actual translation-table writes and invalidation instructions. Neither side may substitute for the other: a perfectly planned direct map is not mapped until architecture code publishes it, and architecture publication is not safe until the portable proof accepts the physical coverage and region permissions. Tests exercise fragmented memory maps, exact capacity failure, empty-block refusal, aarch64 block forms with and without LPA2, and input sizes large enough to prove that lookup and validation remain proportional to the evidence rather than to machine capacity.
        """#)
    }
}
