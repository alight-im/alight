import DocKit

/// DocKit conversion of `AC-022` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-022 — The port-ring continuous-fuzz evaluator lives in the conformance package and directly…", path: "tarwin/decisions/ac/ac-022-the-port-ring-continuous-fuzz-evaluator-lives-in-e6fd8971")
enum DecisionAC022ThePortRingContinuousFuzzEvaluatorE6FD8971 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The port-ring continuous-fuzz evaluator lives in the conformance package and directly drives the production `RingEndpoint` and `PortSubmissions` implementation with hostile shared memory. Its fixed 128-byte input reserves disjoint mutation byte ranges for ring geometry, cursors, operation records and completion capacity, while the first bytes select structural composition. Executions larger than 512 ring entries validate geometry without allocating the backing ring in every fuzz iteration; exact minimum/maximum allocation behavior remains covered by the ring limit tests. Host runs are development evidence only and cannot satisfy acceptance.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 34.1 requires continuous coverage-guided fuzzing of the port-ring protocol on every architecture but does not define input layout, corpus ownership or how completion-capacity backpressure is represented. Disjoint input ranges make each sealed mutation dimension independently accountable, while using the production ring types rather than a parallel model prevents the fuzzer from passing a reimplementation that differs from the kernel mechanism. Bounding ordinary fuzz allocations keeps the always-on fuzzer practical on shared machines without weakening the §32 boundary tests.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1668, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
