import DocKit

/// DocKit conversion of `AC-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-003 — The conformance units are microseconds for latency except probe overhead in…", path: "tarwin/decisions/ac/ac-003-the-conformance-units-are-microseconds-for-latency-except-2f7ac8a5")
enum DecisionAC003TheConformanceUnitsAreMicrosecondsFor2F7AC8A5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The conformance units are microseconds for latency except probe overhead in nanoseconds; 4 KiB fio random work in operations per second; 1 MiB sequential fio in bytes per second; metadata in operations per second; iperf3 in bits per second; TCP_RR in transactions per second; UDP in packets per second; build comparisons in builds per second; SPEC in its published score; guest CPU-bound work in work per second; and power in watts. Every performance result row carries its exact sealed unit as a tenth TSV field; functional pass/fail rows remain nine fields. The v5 archive format is required because v4 performance rows did not machine-bind that unit.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 34.2 requires positive, consistent units but does not assign one to every benchmark. Fixing the units in the controller makes geometric-mean comparisons type-safe and prevents a ratio inversion caused by mixing time-per-operation with operations-per-time; requiring the target-side row to declare the same sealed unit prevents a positive number in the wrong dimension from being interpreted as evidence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 482, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
