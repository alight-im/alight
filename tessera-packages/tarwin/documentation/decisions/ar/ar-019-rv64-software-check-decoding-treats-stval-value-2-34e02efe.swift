import DocKit

/// DocKit conversion of `AR-019` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-019 — rv64 software-check decoding treats stval value 2 as forward-edge CFI and value 3 as…", path: "tarwin/decisions/ar/ar-019-rv64-software-check-decoding-treats-stval-value-2-34e02efe")
enum DecisionAR019Rv64SoftwareCheckDecodingTreatsStval34E02EFE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 software-check decoding treats `stval` value 2 as forward-edge CFI and value 3 as backward-edge CFI when `scause` is synchronous cause 18. Other `stval` values are unknown evidence, never aliased onto one of the CFI classes, and non-software-check traps expose no software-check type.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 5 and 18 make Zicfilp and Zicfiss mandatory but do not restate the architecture's `stval` subtype encoding. Separating forward and backward violations is necessary for exact security reporting and process termination, while preserving unknown values keeps newer software-check types fail-closed instead of misclassified.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1346, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
