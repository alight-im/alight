import DocKit

/// DocKit conversion of `AC-020` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-020 — Hard latency maxima use strict collection-bound tarwin-trace-bound-health v1 evidence…", path: "tarwin/decisions/ac/ac-020-hard-latency-maxima-use-strict-collection-bound-tarwin-092e0636")
enum DecisionAC020HardLatencyMaximaUseStrictCollection092E0636 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hard latency maxima use strict collection-bound `tarwin-trace-bound-health` v1 evidence rather than geometric-mean budget rows. The first such case is `sched.preemption-critical-section`: its sealed definition names the measurement, unit and exact decimal bound, and the capture records positive sample count, worst observed value and violation count beside the collection, architecture and build. Any violation or a worst value above the bound fails even if the result row says pass; malformed, stale, wrong-unit or prose-only evidence is not verified.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.9 says a preemption-disabled critical section must never exceed 20 microseconds, while section 34.2's geometric mean applies to performance benchmarks. Averaging ten traces could hide one hard violation, and the specification does not define the laboratory encoding for the continuous-integration trace check. Reporting the worst value and violation count preserves the hard-bound semantics; requiring only a positive sample count proves nonempty evidence without inventing a trace-length threshold the specification does not state.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1584, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
