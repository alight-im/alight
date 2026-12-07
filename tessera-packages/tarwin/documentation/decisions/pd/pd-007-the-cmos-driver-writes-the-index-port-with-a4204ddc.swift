import DocKit

/// DocKit conversion of `PD-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-007 — The CMOS driver writes the index port with bit 7 clear (NMI enabled) on every access…", path: "tarwin/decisions/pd/pd-007-the-cmos-driver-writes-the-index-port-with-a4204ddc")
enum DecisionPD007TheCmosDriverWritesTheIndexA4204DDC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The CMOS driver writes the index port with bit 7 clear (NMI enabled) on every access, waits out update-in-progress with a bounded poll, accepts a reading only when two consecutive snapshots agree, and reports a cleared VRT bit or out-of-range fields as a hardware error instead of a time. Without an ACPI century register a two-digit year means 2000-2099.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec is silent. Masking NMI from a user-space driver would hide machine checks; a torn or invalid reading returned as time would corrupt the system clock; no Tarwin target predates 2000.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2157, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
