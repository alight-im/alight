import DocKit

/// DocKit conversion of `TL-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TL-001 — Task lifecycle composition owns a fixed-capacity koid-indexed registry outside…", path: "tarwin/decisions/tl/tl-001-task-lifecycle-composition-owns-a-fixed-capacity-koid-6fe54130")
enum DecisionTL001TaskLifecycleCompositionOwnsAFixed6FE54130 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Task lifecycle composition owns a fixed-capacity koid-indexed registry outside `ProcessCallState`: admission joins a created process to `KernelMemoryPressure` with its initial band and footprint, standing kicks narrow the band and serialize freeze/thaw memory marks through one sleeping mutex, termination queues the address space once and retires pressure once, and scheduler/I/O consumers receive only the projected `ioRank`, `cpuShare`, `maxQos` and frozen fields. Stale lifecycle tokens carry a slot generation, while jetsam resolves a koid back to the pinned task-space process only through the live registry record.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 11.1 requires frozen processes to be first in line for memory reclamation and job policy to shape scheduling and I/O, while section 11.5 requires exact teardown ordering; it does not say where the memory-pressure token, address-space name and teardown-once state live. Keeping them outside `ProcessCallState` preserves the task package boundary and lets the composition fail closed without editing object storage. The AVL index gives logarithmic lookup with no population scan; the generation rule prevents a stale teardown from affecting a recycled process slot. Benchmark: `LifecycleIndexTests.testKoidLookupBenchmarkWithLargeUnrelatedPopulation`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2937, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
