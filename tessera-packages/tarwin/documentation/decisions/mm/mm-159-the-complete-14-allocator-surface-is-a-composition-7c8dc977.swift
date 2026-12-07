import DocKit

/// DocKit conversion of `MM-159` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-159 — The complete §14 allocator surface is a composition object over caller-owned…", path: "tarwin/decisions/mm/mm-159-the-complete-14-allocator-surface-is-a-composition-7c8dc977")
enum DecisionMM159TheComplete14AllocatorSurfaceIs7C8DC977 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The complete §14 allocator surface is a composition object over caller-owned small-heap, large-object, object-metadata, job-charge and weak-token storage. It provisions a first-use or exhausted exact type/size zone from already owned small backing with a 4 KiB target population and at most the fixed 64-slot bitmap, then invokes the composition reclaimer only between failed sleepable attempts; `AnyContext` never invokes it. Current CPU/job identity and counted/unique destruction are composition inputs, weak references occupy fixed opaque token slots, and every entry point is exactly the kcore `KernelAllocator` protocol surface — size and alignment as `UInt64`, the type identity named `type`, the descriptor passed as a raw pointer and the `KernelAllocationContext` flags carried by allocation, counted and unique allocation, and reallocation alike, with no private duplicate vocabulary. The surface follows kcore's mutating-protocol serialization contract: composition supplies the context-appropriate exclusion, and reclamation is invoked outside serialized attempts.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §14.1 defines flags-carrying allocator entries and §14.5 requires `Sleepable` allocation to wait for reclamation, but neither names the kernel-composition boundary for current-thread identity, destruction or reclamation epochs. Making them explicit inputs preserves §8.2's no-implicit-allocation rule and keeps the caller's serialization boundary exact without sleeping or invoking re-entrant memory mutation in the middle of an update. A bounded 4 KiB slab target is an implementation placement choice: exact type/size keys preserve isolation, the fixed 64-bit slot bitmap bounds the choice, and smaller populations use edge fragments without rescanning or reallocating metadata.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1248, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
