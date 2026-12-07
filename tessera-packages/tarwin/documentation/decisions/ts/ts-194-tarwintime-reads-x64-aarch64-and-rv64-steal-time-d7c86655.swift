import DocKit

/// DocKit conversion of `TS-194` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-194 — TarwinTime reads x64, aarch64 and rv64 steal-time records as ParavirtualStealTime.read…", path: "tarwin/decisions/ts/ts-194-tarwintime-reads-x64-aarch64-and-rv64-steal-time-d7c86655")
enum DecisionTS194TarwintimeReadsX64Aarch64AndRv64D7C86655 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TarwinTime` reads x64, aarch64 and rv64 steal-time records as `ParavirtualStealTime.read` with each format's exact sequence discipline: versioned consistent copies for x64 and SBI, one atomically stored count for Arm whose nonzero revision or attributes word is corruption rather than evidence. The sample carries both the lifetime stolen nanoseconds and the currently-preempted bit.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23.7 requires steal-time accounting and the preempted bit is the evidence contended-lock waiters need before deciding spinning is pointless. The three formats differ in layout and sequence discipline, so one reader per format with exact parity is the only correct consumption; treating any of them as another either reads the wrong offsets or accepts torn state. Tests: `ParavirtualStealTimeTests` exact readback per format, mid-update and corruption refusal, concurrent-publisher consistency.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 32, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
