import DocKit

/// DocKit conversion of `EX-112` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-112 — Loopback worker generations publish transmit frames directly into the pump reinjection…", path: "tarwin/decisions/ex/ex-112-loopback-worker-generations-publish-transmit-frames-359dbb4b")
enum DecisionEX112LoopbackWorkerGenerationsPublishTransmitFrames359DBB4B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Loopback worker generations publish transmit frames directly into the pump reinjection queue instead of a bridge or driver queue, and the loop pass drains that queue until empty inside the same pass. The endpoint-visible request-response microbenchmark is a host measurement harness only; the §21.6 ≤ 8 µs assertion remains reserved for the native reference-device performance gate.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.4 defines loopback as a driverless interface whose transmit path loops into input, and §21.6 gives a latency target that a cross-pass hop cannot meet. Making reinjection the composed transmit publication is the narrow consequence of those rules. Host debug timings are machine and build dependent, so they can diagnose regressions but cannot accept or reject the reference-device target.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 902, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
