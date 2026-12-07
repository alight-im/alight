import DocKit

/// DocKit conversion of `OB-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-007 — Performance samples use a bounded 2,072-byte little-endian record: backend, Monotonic…", path: "tarwin/decisions/ob/ob-007-performance-samples-use-a-bounded-2-072-byte-5ef5175c")
enum DecisionOB007PerformanceSamplesUseABounded25EF5175C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Performance samples use a bounded 2,072-byte little-endian record: backend, Monotonic timestamp, target and at most 128 frame-pointer PCs plus 128 shadow-stack PCs. Architecture code validates frame translation, alignment, stack extent and direction through callbacks; statistical backends (Arm SPE, Intel PEBS and AMD IBS) are explicit sample sources rather than optional annotations. PCs are written before the fixed header and publication happens only after complete success.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.3 requires call chains and use of statistical extensions but no sample encoding. Architecture-neutral code cannot know stack direction or frame layout, while a fixed cap is necessary in an interrupt/PMU path; writing data before the header prevents a partial chain from becoming a sample.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 397, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
