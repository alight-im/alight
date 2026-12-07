import DocKit

/// DocKit conversion of `MM-222` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-222 — TarwinMemoryKernel publishes, settles and revokes user translations through one…", path: "tarwin/decisions/mm/mm-222-tarwinmemorykernel-publishes-settles-and-revokes-user-2ac8d676")
enum DecisionMM222TarwinmemorykernelPublishesSettlesAndRevokesUser2AC8D676 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TarwinMemoryKernel` publishes, settles and revokes user translations through one boundary, `KernelAddressTranslations` (`remove`, `revokeWrite`, `settle`, `addressSpaceEnded`, each naming an address-space slot), which a `MemoryCallMachine` supplies as `translations`; section 13.8 names the fault's outcomes but not how a kernel with many address spaces reaches the tables. (a) `KernelTranslationSpace<Format, Tables>` is the conformer over `UserTranslations` and one `TranslationTableMemory` per address-space slot in storage the composing kernel pins; `attach` builds a root and returns its address, `detach` returns the table memory after the address space ended. `NoAddressTranslations` is the conformer of a composition that publishes nothing: it revokes trivially and settles a publishable fault as `tablesRefused`, never as resolved. (b) `KernelMemorySpace.pageFault` is the fault entry: a kernel-origin fault outside a user copy is a kernel panic without the lock; everything else runs under the memory lock, so resolve and publish of one fault are atomic against every Memory call and every other fault. (c) The object-to-address-space index of MM-221(d) now records every mapping (shared, private clone, file), through `mappingAdded` and `mappingRemoved`, so a revocation asks exactly the address spaces that map the object or an object sharing the frame (`forEachFrameSharer`), then each one's mappings of the range. (d) What revokes: `Memory.unmap`, `protect` and `decommit` of a mapping remove the caller's range; a copy-on-write snapshot (`Memory.slice` option 1, a private mapping) revokes write in every address space before the frames become shared; decommitting an object's pages removes them in every address space; a write that will replace a copy-on-write frame (a write fault, or `Memory.write` through a handle) removes that page's translations in every address space first, because a stale translation would keep reading the frame the write left; a device pin (`KernelMemorySpace.pinObject`, with `mappedPage(at:in:)` naming the object page behind a user address) does the same before the pin gives a shared page a frame of its own; reclamation (`KernelMemorySpace.reclaimStep`) removes a page's translations before compressing it. `Memory.commit` only adds frames to pages that have none, so it revokes nothing. (e) Teardown ends the tables first (one invalidation of the whole context, then the tables are destroyed), then unmaps, so unmapping a dead address space costs no per-range invalidation. (f) A table memory that refuses during a revocation fails the operation with what was already revoked left revoked, which costs those pages one fault and never leaves a stale translation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.8 requires a fault to resume only once the translation exists, and section 13.3's snapshot and copy-on-write rules are only true if no processor keeps a writable or stale translation; with several address spaces the caller's tables are not enough. AGENTS.md forbids a cost that grows with unrelated things, so the revocation goes through the index and never visits an address space that does not map the object. Tests `tarwin-mm/memory-kernel/Tests/TarwinMemoryKernelTests/TranslationTests.swift` (16 cases over real four-level tables: publish, store read back through the handle, read-only never writable, unmap, snapshot and private mapping isolation, copied frame seen by every mapping, handle write seen through every translation, decommit, a device pin, reclaim, teardown returning every table frame, refusing tables, a kernel that publishes nothing); `MemorySpaceBenchmarkTests.swift` (a write fault and a revoking snapshot among 4 against 4,096 other address spaces; revocation per sharer at 64 against 4,096 sharers)
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2666, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
