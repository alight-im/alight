import DocKit

/// DocKit conversion of `DV-066` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-066 — DeviceKit fuzz campaigns are deterministic byte-input campaigns parameterized by the…", path: "tarwin/decisions/dv/dv-066-devicekit-fuzz-campaigns-are-deterministic-byte-input-e5204017")
enum DecisionDV066DevicekitFuzzCampaignsAreDeterministicByteE5204017 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        DeviceKit fuzz campaigns are deterministic byte-input campaigns parameterized by the side under test (family client protocol or simulated device response), seed, iteration count, input bound, corpus bound and cooperative operation budget. Valid seeds execute exactly once in supplied order even when only the corpus-capacity prefix is retained for mutation, then mutation is local bounded SplitMix64-driven bit/byte/splice/edge-integer mutation; inputs that reach new adapter-reported coverage enter the bounded corpus. A target must consume budget for work it performs, completion with zero consumption is invalid, exhaustion before completion is the deterministic hang oracle, and a violation returns the exact iteration and unminimized input for reproduction. Process memory isolation, watchdog termination/recovery, persistent corpus storage and continuous scheduling remain CI composition obligations.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §20.4 requires two-sided continuous driver fuzzing but does not define input generation, coverage retention or hang detection in portable conformance code. Deterministic mutation and exact failure capture make a failing CI run reproducible instead of probabilistic evidence. Coverage admission is necessary for the campaign to reach protocol states longer than its seeds, while a cooperative budget is the only portable synchronous execution bound; it does not replace the process watchdog because portable library code cannot preempt arbitrary driver execution. Keeping isolation and scheduling in CI composition preserves the specification's process boundary rather than pretending a same-process harness proves memory safety.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1174, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
