import DocKit

/// Conceptual guide to aarch64 translation, cache and memory-protection state.
@DocPage(title: "aarch64 memory and translation", path: "tarwin/arch-aarch64/memory-translation")
enum TarwinAarch64MemoryTranslationGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin's aarch64 memory architecture is exact by construction. The package fixes a 16 KiB granule and a two-half stage-one translation regime for the EL2&0 host: TTBR0 names user roots with an address-space identifier and TTBR1 names the kernel upper half. The architecture package owns descriptor encodings, root-register shape, live replacement ordering and invalidation operands. It does not decide which pages exist; that is memory-composition policy.
        """#)

        DocText("Descriptor formats").docHeading(1).tocID("descriptor-formats")

        DocText(#"""
        The baseline format is the 48-bit stage-one regime. FEAT_LPA2 is represented as an explicit alternate descriptor format because it changes output-address width, root and leaf encodings, TLB range operands and kernel virtual-range placement. A composition supplies the format it has proved; a descriptor helper never probes silently or guesses from the size of a physical address. Reserved bits remain reserved rather than being opportunistically reused.
        """#)

        DocText(#"""
        Kernel descriptors separate ordinary cached memory, read-only memory, executable text, device memory, tagged memory and guard or invalid state. The direct map is built from aligned 32 MiB level-two blocks rather than a mixture of guessed block sizes. User leaves carry exact write, execute and privilege evidence and, when FEAT_S1PIE is present, use the permission-indirection regime instead of legacy permission bits.
        """#)

        DocText("User roots and ASIDs").docHeading(1).tocID("user-roots-asids")

        DocText(#"""
        A user root publication is more than a table pointer. It carries the machine-wide translation-control witnesses, memory-attribute indirection, permission-indirection state and the ASID in the architectural bits of TTBR0. The ASID width is machine evidence: an identifier that does not fit the implemented width is invalid even if the encoding field could hold it. CnP remains clear because Tarwin does not publish a root as common-to-all-processes without a composition that has proved sharing.
        """#)

        DocText(#"""
        ASID assignment is generation-based. Reuse is safe only after the invalidation evidence that makes stale translations unreachable. Architecture code exposes capacity, encoding and invalidation primitives; kcore and memory composition own generation allocation and CPU publication ordering. This separation keeps the architecture package free of allocation while making the boundary at which stale TLB state could otherwise survive explicit.
        """#)

        DocText("Live table edits").docHeading(1).tocID("live-table-edits")

        DocText(#"""
        A live descriptor replacement is ordered by what the old and new entries mean, not by a universal flush. Installing an entry over an invalid descriptor is a store; removing a translation is a store followed by invalidation; changing a leaf without changing memory type or permissions can use the architecture's break-before-make alternatives only where their ordering requirements are met. Large contiguous extents are encoded as their architectural contiguous leaf sets or block forms exactly, never by pretending one bit makes unrelated pages contiguous.
        """#)

        DocText(#"""
        Invalidation plans expose each architectural operation in sequence. Single-page inner-shareable broadcasts are the mandatory baseline. FEAT_TLBIRANGE is an optimization layered over exact operands and falls back at encoding boundaries instead of rounding outside the requested interval. Stage-two invalidation additionally carries the virtual machine context and input-address width explicitly, since those facts change the operand encoding and cannot be recovered from the host root.
        """#)

        DocText("Cache maintenance").docHeading(1).tocID("cache-maintenance")

        DocText(#"""
        Data-cache maintenance derives its stride from CTR_EL0.DminLine: four bytes shifted by the discovered log2 word count. No line size is assumed. Clean and flush accept any nonempty representable byte range because they preserve dirty bytes even in partially covered lines. Invalidate is admitted only for a whole-line ownership span because it discards dirty data without writeback; partial-line invalidation would destroy bytes outside the caller's range.
        """#)

        DocText(#"""
        The freestanding sequence maintains every touched line in ascending order to the point of coherence and surrounds the loop with system barriers. The leading barrier orders prior CPU writes before maintenance and the trailing barrier orders completion before the device-visible operation or later CPU read. Written-instruction synchronization uses the discovered instruction and data line geometry and performs the data clean, instruction invalidate and synchronization ordering as one architectural primitive.
        """#)

        DocText("Memory tagging").docHeading(1).tocID("memory-tagging")

        DocText(#"""
        Memory Tagging Extension state is treated as part of translation and execution, not as a debugging decoration. Allocation tags have 16-byte granularity, tags live in the architectural top-byte field, and tagged translations use the memory-attribute encoding reserved for tagged normal memory. Context switches and first user entries preserve or establish tag-checking state only under machine-wide feature evidence. Synchronous and asynchronous tag-check fault syndromes remain exact so memory ownership code can distinguish a tag failure from an ordinary translation or permission fault.
        """#)

        DocText("Hardware update bits").docHeading(1).tocID("hardware-update-bits")

        DocText(#"""
        Hardware access and dirty updates are optional architectural machinery whose use requires exact descriptor support. The package models the update bits and their interactions with permissions and live edits explicitly. Dirty evidence is never inferred from a write fault after the fact when hardware has already been asked to track it, and software-only fallback remains a memory-composition decision rather than an accidental mixed mode.
        """#)

        DocText(#"""
        FEAT_HAFT adds access aging to table descriptors, not merely to leaves. Bit 10 of a table descriptor is aging evidence rather than a permission: clearing it never faults and hardware sets it again when a walk visits that table. Descriptor construction therefore starts table links clean, validators preserve either state, and rearming is an exact descriptor transformation. A hardware update must never make the package's own private-root walker report corruption; equally, accepting the architectural access bit is not license to mask foreign hierarchical permission, attribute or reserved bits. Table validation reconstructs the complete encoding and rejects everything that is not the architecture package's exact link.
        """#)

        DocText(#"""
        This design deliberately separates evidence production from aging policy. Architecture primitives expose constructors, exact state readers and clean rearm encodings. Memory composition decides whether the feature is machine-wide, when rearming is safe, which translations are sampled and how a clear-to-set transition influences reclaim. That boundary matters on asymmetric systems: publishing pre-accessed links on unproved hardware or treating a table access bit as a software permission would silently lose either safety or evidence.
        """#)

        DocText("What remains composition").docHeading(1).tocID("composition-boundary")

        DocText(#"""
        The architecture package does not allocate frames, choose eviction policy, decide large-page promotion, reverse-map user memory or know which object owns a mapping. Callers supply pinned backing and prove physical contiguity for contiguous descriptors. They also choose when a live edit may sleep, which CPUs need shootdown participation and how memory pressure reacts to dirty or accessed evidence. Keeping those choices outside the architectural layer is what makes the primitive boundary small enough to validate exhaustively.
        """#)
    }
}
