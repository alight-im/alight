import DocKit

/// DocKit conversion of `BO-105` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-105 — Kernel heap establishment is planned as one upper-half allocator-range layout whose…", path: "tarwin/decisions/bo/bo-105-kernel-heap-establishment-is-planned-as-one-upper-614fe3ea")
enum DecisionBO105KernelHeapEstablishmentIsPlannedAs614FE3EA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel heap establishment is planned as one upper-half allocator-range layout whose first pages are guard, heap object, guard, large-range port view, guard and then the heap extent. The extent is one sixteenth of usable memory clamped to 4 MiB through 512 MiB and rounded up to a page because it is established through page mappings. Device mappings descend from the range end with one unmapped page beneath each mapping and never cross the heap end. Establishment itself is one-shot ordering evidence: handoff admission, memory inventory, complete processor publication and machine-security activation must each happen exactly once in that order, with layout and ordering refusals exposed as exact public failure evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        IM-037 already chooses the heap shape and IM-044 the machine-wide ordering, but they do not define how boot establishment exposes malformed geometry or repeated and out-of-order transitions. Making the layout a validated proof object keeps the randomized allocator base authoritative rather than letting the planner choose a replacement address, and one-shot transition evidence makes the established order enforceable rather than caller discipline. The guard, sizing and downward device-mapping rules restate IM-037 and IM-044 in fixed boot evidence rather than extending them. Tests: `KernelHeapEstablishmentTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3104, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
