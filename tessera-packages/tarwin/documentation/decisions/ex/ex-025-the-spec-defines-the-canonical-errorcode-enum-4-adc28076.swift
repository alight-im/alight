import DocKit

/// DocKit conversion of `EX-025` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-025 — The spec defines the canonical ErrorCode enum (§4): NotEntitled is 5 and QuotaExceeded is 32.", path: "tarwin/decisions/ex/ex-025-the-spec-defines-the-canonical-errorcode-enum-4-adc28076")
enum DecisionEX025TheSpecDefinesTheCanonicalErrorcodeADC28076 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The spec defines the canonical ErrorCode enum (§4): NotEntitled is 5 and QuotaExceeded is 32. Earlier rows and providers that mapped NotEntitled to AccessDenied (4) or quota exhaustion to TooManyHandles (33) are superseded; 33 remains correct only for handle-table exhaustion.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The enum exists in the spec but was overlooked when the first providers were written; this row corrects EX-024 and the crash-reporter/power mappings.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 707, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
