import DocKit

/// DocKit conversion of `TS-052` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-052 — Extended-vector laziness is a per-thread use mask for SVE/SME/AMX: first use enables…", path: "tarwin/decisions/ts/ts-052-extended-vector-laziness-is-a-per-thread-use-d55f00ca")
enum DecisionTS052ExtendedVectorLazinessIsAPerD55F00CA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Extended-vector laziness is a per-thread use mask for SVE/SME/AMX: first use enables once, used units remain in the switch mask for the thread lifetime, and never-used units cost no save. The kernel-FP bracket itself remains architecture-owned, with SchedulerHeart forwarding only the live thread identity so nesting state cannot diverge.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §12.10 requires lazy extended-unit behavior but does not define a portable representation. A use mask is the smallest fact architecture implementations must preserve across switch and migration; putting nesting depth in the scheduler would duplicate the per-CPU architectural truth and break under interrupted or nested kernel execution.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 878, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
