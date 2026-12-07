import DocKit

/// DocKit conversion of `TS-028` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-028 — Idle duration prediction is the interval until the caller's next programmed wake event…", path: "tarwin/decisions/ts/ts-028-idle-duration-prediction-is-the-interval-until-the-187a0f7a")
enum DecisionTS028IdleDurationPredictionIsTheInterval187A0F7A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Idle duration prediction is the interval until the caller's next programmed wake event; no event is unbounded and a past event predicts zero. The governor does not synthesize a utilization-style history.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.7 requires prediction but defines no estimator. In a tickless kernel the next wake is the only hard time bound supplied to idle entry; event-driven wakes remain protected by the QoS latency bound rather than by speculative history.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 669, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
