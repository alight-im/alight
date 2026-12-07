import DocKit

/// DocKit conversion of `PD-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-003 — The Input ring carries a report as a run of fragments in A.4 request records: a 20-byte…", path: "tarwin/decisions/pd/pd-003-the-input-ring-carries-a-report-as-a-e83687bf")
enum DecisionPD003TheInputRingCarriesAReportE83687BF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The Input ring carries a report as a run of fragments in A.4 request records: a 20-byte header (timestamp, per-device sequence, length, kind, first/last/loss flags, fragment offset, device index) then report bytes. The writer never waits: a report that finds no room is dropped whole and the next delivered report carries a loss mark. The reader discards any run whose fragments do not add up and tracks a bounded number of devices.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §13.2 names the ring and the 1 ms bound but not the record layout or overflow behavior; A.4 fixes records at 64 or 128 bytes while reports reach kilobytes. Dropping newest-whole keeps the interrupt path bounded and never delivers half a report; the reader is in another trust domain.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2153, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
