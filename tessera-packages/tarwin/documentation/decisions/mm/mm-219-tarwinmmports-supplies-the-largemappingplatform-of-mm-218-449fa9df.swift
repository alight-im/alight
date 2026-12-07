import DocKit

/// DocKit conversion of `MM-219` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-219 — TarwinMMPorts supplies the LargeMappingPlatform of MM-218 on each architecture…", path: "tarwin/decisions/mm/mm-219-tarwinmmports-supplies-the-largemappingplatform-of-mm-218-449fa9df")
enum DecisionMM219TarwinmmportsSuppliesTheLargemappingplatformOfMm449FA9DF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TarwinMMPorts` supplies the `LargeMappingPlatform` of MM-218 on each architecture (`tarwin-mm/ports/Sources/TarwinMMPorts/KernelLargeRange.swift` and `KernelLargeRangeAarch64.swift`, `KernelLargeRangeX64.swift`, `KernelLargeRangeRv64.swift`). Choices: (1) a change flips only the leaf's valid or present bit in place and keeps frame, permissions and attributes in the entry, so exposing needs no record of what was mapped and no table page. `KernelLargeRangeTables` is made only over a range whose every page already has a page leaf in tables inside the composition's direct map; a block leaf or a missing table refuses the range. (2) Withdrawn leaves: aarch64 clears bit 0 (bits[1:0] = 0b10, which the walk reads as invalid); rv64 clears V; x64 clears P and stores the address bits inverted, so a not-present entry names no frame a speculative walk could use (L1TF), and an all-zero x64 entry is not one of the range's pages. (3) Entries are stored directly or through the composition's gated writer (`KernelEntryStore`, a C function given the table frame, index, entry and slot). Since `expose` and `withdraw` cannot fail, a store the writer refuses or an invalidation the architecture package refuses is counted (`refusedChanges`, `refusedInvalidations`, `intact`) for the composition to treat as a fatal integrity failure. (4) aarch64 needs no `settle`: `withdraw` invalidates with the broadcast `TLBI VALE1IS` per 16 KiB page up to the architecture package's `armLiveEditMaximumInvalidations`, beyond that `VMALLE1IS`, and the routine ends with `DSB ISH; ISB`, so the withdrawal holds on every processor at return without waiting on one. `expose` issues one `VALE1IS` for the first page because that routine is the architecture package's only way to the barriers a newly valid entry needs before its first use. (5) x64 and rv64 invalidate on the calling processor in `withdraw` and note the extent in one atomic word (`KernelRangePending`: the union of page numbers withdrawn since the last settle). `settle` takes the word and runs the composition's `KernelRangeCarrier` (a C function `(context, start, end)`, `start == end` meaning every translation, which must return after every processor ran the invalidation); when the extent cannot be named page by page, or the carrier refuses it, it asks for everything, and a refusal of that clears `intact`. A composition with one processor passes no carrier. (6) x64 `expose` invalidates nothing: a processor does not cache a not-present entry. rv64 `expose` fences the calling hart unless it has Svvptc; another hart may still fault on a page exposed a moment ago, and its trap handler asks `resolvesFault(at:)`, which is true exactly for a reachable page of the range, and retries. (7) rv64 fences at most `rvKernelRangeMaximumFences` pages one by one, beyond that everything; x64 follows `x64LiveEditMaximumInvalidations`. Tests: hosted `tarwin-mm/ports/tests/TarwinMMPortsTests/KernelLargeRangeTests.swift`; on machines `tarwin-mm/ports/tests/LargeRangeProbe/run.sh`, `LargeRangeProbeX64/run.sh`, `LargeRangeProbeRv64/run.sh`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 14.4 and 13.2 say what must be unreachable and when, not how a kernel range's leaves are edited or how the other processors are reached from under the heap lock. Keeping the frame in the entry makes both changes one store per page whose cost does not depend on the range's size (measured over 2^20 pages). The linked kernel starts no heap (IM-017), so no composition passes these platforms or a multi-processor carrier yet.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2663, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
