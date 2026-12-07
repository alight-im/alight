import DocKit

/// DocKit conversion of `OB-089` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-089 — Boot diagnostics are constructed where the boot package's semantic evidence exists…", path: "tarwin/decisions/ob/ob-089-boot-diagnostics-are-constructed-where-the-boot-package-5683ac59")
enum DecisionOB089BootDiagnosticsAreConstructedWhereThe5683AC59 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Boot diagnostics are constructed where the boot package's semantic evidence exists: `bootSetError` values 1 and 2 become TARWIN-B0001 and TARWIN-B0002; an ordinary fallback is TARWIN-B0003 only when recovery was not requested, the active slot number was valid, the other slot was selected and the active slot was unconfirmed with exactly zero tries; a mandatory CPU feature missing before kernel entry is TARWIN-B0004 with the boot package's feature number in detail. Successful boot outcomes produce no report.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 35 names the four boot diagnostics but the boot package's APIs report signatures, rollback floors, slot state and CPU feature sets rather than diagnostic labels. Keeping the conversion beside the log adapters avoids two copies of the boot policy drifting; zero tries distinguishes exhaustion from a corrupt larger count.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 390, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
