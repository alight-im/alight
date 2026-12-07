import DocKit

/// DocKit conversion of `OB-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-013 — Sampling backend selection is centralized in preferredPerformanceSampleBackend: exactly…", path: "tarwin/decisions/ob/ob-013-sampling-backend-selection-is-centralized-in-0b841940")
enum DecisionOB013SamplingBackendSelectionIsCentralizedIn0B841940 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Sampling backend selection is centralized in `preferredPerformanceSampleBackend`: exactly one statistical extension (Arm SPE, Intel PEBS or AMD IBS) is mandatory when present, otherwise frame-pointer sampling is preferred and shadow-stack-only sampling is the fallback. Inconsistent discovery reporting multiple vendor extensions yields no valid backend.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.3 says the statistical extensions are used where present but does not define precedence or inconsistent hardware discovery. Centralizing selection prevents each call site from silently falling back to frame chains on extension hardware; treating contradictory vendor capabilities as invalid avoids serializing samples under the wrong architecture backend.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 403, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
