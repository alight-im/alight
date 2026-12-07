import DocKit

/// DocKit conversion of `TS-048` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-048 — Job thaw reports complete(released) or pending(released, unreleased).", path: "tarwin/decisions/ts/ts-048-job-thaw-reports-complete-released-or-pending-released-03532ded")
enum DecisionTS048JobThawReportsCompleteReleasedOr03532DED {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Job thaw reports `complete(released)` or `pending(released, unreleased)`. Stops still frozen through another ancestor are neither released nor counted as unreleased; because the job-word thaw is idempotent, repeating thaw is the retry path even after that word has cleared.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 11.1 requires frozen threads to stay stopped until thaw but does not define partial scheduler-release failure. A bare count makes a retry-required stop indistinguishable from an empty thaw; explicit pending state preserves fail-closed visibility without re-freezing the job or rolling back threads already released.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 874, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
