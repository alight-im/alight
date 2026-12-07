import DocKit

/// Conceptual guide to the kernel image's own memory model: the position
/// lattice, the protection map, the separately randomized startup ranges
/// and the first translation tables the kernel builds for itself.
@DocPage(title: "Kernel image memory model", path: "tarwin/image/kernel-memory-model")
enum KernelMemoryModelGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        The `TarwinImage` target is the kernel-linkable, non-allocating half of the package. Where the hosted tools produce and verify image bytes, this target defines what those bytes mean to the kernel that runs them: which virtual positions the image may occupy, which protections each extent receives, how the startup ranges around the image are randomized independently, and how the kernel builds its first translation tables before any relocated pointer can be followed. Everything here is evidence the kernel re-proves at entry rather than trusts, because the handoff is only a claim until the kernel checks it against the architecture's fixed rules.
        """#)

        DocText("The position lattice").docHeading(1).tocID("the-position-lattice")

        DocText(#"""
        Section 7.6 fixes the kernel's virtual base to one of exactly 2^18 aligned positions in the architecture's kernel region — eighteen bits of placement entropy, never a continuous range. The distance between adjacent positions is one last-level block of the architecture's kernel page tables (32 MiB with aarch64's 16 KiB granule, 2 MiB with 4 KiB pages), so a kernel image can always be block mapped at whatever position the draw selects. The one-gibibyte image-extent ceiling exists for the same reason: every one of the 2^18 positions must be able to hold the complete measured extent, so the extent can never outgrow the lattice.
        """#)

        DocText(#"""
        The lattice is a single definition shared by producer, boot loader and kernel. tarboot draws the position; the kernel re-proves the handed-off virtual and physical base against the same position set and the exact measured geometry before trusting any relocated pointer. `admitKernelPlacement` is that admission: a base outside the position set, an extent that wraps or exceeds the lattice, or geometry that disagrees with the authenticated image bytes is corruption evidence, never a near miss to repair.
        """#)

        DocText(#"""
        Physical placement is independent of the virtual lattice. It is uniform over every start in ordinary RAM that satisfies the image's strictest authenticated load alignment and fits the exact measured extent. The ELF file length is never the reservation size: the measured extent is the zero-based PT_LOAD span rounded to the architecture page, including the deliberately unmapped header page and every alignment gap between protection classes.
        """#)

        DocText("The protection map").docHeading(1).tocID("the-protection-map")

        DocText(#"""
        The kernel image is divided into four protection classes, in ascending order: code is read-execute, read-only data is read-only, relocated read-only data is written only by tarboot's relative relocations and read-only once the kernel maps itself, and writable data never becomes executable. Nothing in the image is ever writable and executable at once; code is never writable at all. The classes are page separated by the producer so no protection page is shared with another class, and the first page of the image is unmapped so image-relative address zero names no valid kernel memory.
        """#)

        DocText(#"""
        `KernelImageExtents` is the kernel-side shape of that map. The link defines one symbol per class boundary; the kernel reads them position independently and constructs the extents only when the boundaries are page aligned, ascending, start above the unmapped header page, carry nonempty code and respect the lattice ceiling. Empty trailing classes collapse onto the next boundary rather than manufacturing zero-length mappings. Non-kernel roles share the same ascending protection-class shape through `NativeImageExtents` but deliberately without the one-gibibyte ceiling, because no fixed position lattice constrains a system executable, framework or driver.
        """#)

        DocText("Startup randomization").docHeading(1).tocID("startup-randomization")

        DocText(#"""
        tarboot randomizes only the image. Section 7.6 randomizes the direct map, the allocator's regions and the per-CPU areas separately at startup, and section 13.14 adds the kernel stacks as a fourth range. These are the kernel's own draws, made from independent fresh words of the kernel generator once it is seeded from the boot entropy seed — never derived from the image placement, never shared between ranges.
        """#)

        DocText(#"""
        Each range owns a fixed disjoint window of the upper 2^47 bytes, present on every supported translation width and below the kernel image region, so no draw can collide with another range or with the image whatever the machine's memory size. A draw picks one granule-aligned base uniformly among every base at which the whole range still fits inside its window. The direct map slides by the largest block the architecture maps physical memory with; the other ranges slide by one last-level block.
        """#)

        DocText(#"""
        Uniformity is exact, not approximate. `chooseKernelUniformIndex` rejects the biased tail of the word space and draws fresh words rather than folding the remainder into low positions, because modulo reduction would make low ranks measurably more likely. A rejected word is never reused, a range larger than its window is refused rather than clipped, and a layout that cannot draw fails closed instead of booting with caller-chosen or predictable addresses. The draws cost nothing at scale: they are fixed-width arithmetic over one word each, not a scan of the memory inventory.
        """#)

        DocText("First translation tables").docHeading(1).tocID("first-translation-tables")

        DocText(#"""
        tarboot enters the kernel at its physical placement with relative relocations already applied for the randomized virtual base, but no relocated pointer can be followed until the kernel maps its own image at that base. `KernelBootTables` is the architecture-neutral builder of those first tables: it writes them into storage inside the image, driven by a `KernelTableFormat` describing the architecture's walk shape — granule, index bits per level, level count, the largest level at which a leaf may be installed and the possibly narrower root table — and by pure entry encodings the architecture package supplies. The builder itself contains no architecture-specific knowledge, so the same construction logic is proven once and instantiated per target.
        """#)

        DocText(#"""
        `TarwinImage` is compiled with strict memory safety because these tables run before the kernel has any fault isolation to catch a mistake. The raw table memory enters only through the explicitly unsafe construction, adoption and direct-map boundaries; after those boundaries are established, allocation, mapping, clearing and walking are safe operations over the builder's checked ownership invariants. That matches the rest of the model: unsafe memory capability is admitted once as evidence, then every subsequent operation re-proves the extent it touches instead of exposing pointer arithmetic as the kernel composition's normal vocabulary.
        """#)

        DocText(#"""
        The image's own pool is deliberately finite, and the builder continues past it in frames the kernel's page allocator supplies, reached through the direct map (IM-019). This is what lets the table construction cover the image, the direct map and the startup ranges without either over-reserving image pages for the worst machine or depending on heap allocation the kernel does not yet have. Mappings are installed with exact leaf sizes: large blocks where an aligned extent fills them, small pages at the edges, so no hole or unrelated memory is rounded into the kernel's translation.
        """#)

        DocText(#"""
        The builder's benchmarks are part of the contract: mapping a gibibyte-scale image and direct map, and mapping scattered pages through supplied frames, stay bounded in the work the walk actually requires. Table construction is boot-critical path on every machine, so its cost may not grow with unrelated memory inventory or machine size.
        """#)

        DocText("Why the kernel re-proves everything").docHeading(1).tocID("why-the-kernel-re-proves-everything")

        DocText(#"""
        None of these types trust the boot chain. The position lattice is recomputed from the architecture definition, not read from the handoff. The protection map comes from link symbols inside the signed image, not from loader claims. Startup draws consume fresh kernel randomness, not handoff words. The translation tables are built by the kernel in memory it owns. The handoff's role is to supply physical evidence — where memory is, where the boot set is, what entropy the machine collected — and the boot-options validation boundary proves that evidence coherent; the memory model then uses only what survives both proofs.
        """#)
    }
}
