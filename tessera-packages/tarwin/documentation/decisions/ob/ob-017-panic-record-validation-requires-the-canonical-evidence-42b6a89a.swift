import DocKit

/// DocKit conversion of `OB-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-017 — Panic-record validation requires the canonical evidence order after the cause…", path: "tarwin/decisions/ob/ob-017-panic-record-validation-requires-the-canonical-evidence-42b6a89a")
enum DecisionOB017PanicRecordValidationRequiresTheCanonical42B6A89A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Panic-record validation requires the canonical evidence order after the cause: repeating register/backtrace TLV pairs whose payloads name the same zero-based next CPU index, followed by exactly one log tail and one trace tail with no trailing bytes. A register payload must contain registers, a backtrace payload whole eight-byte PCs, and the CPU sequence must start at zero without gaps.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.4 requires registers of every CPU, backtraces and the log and trace tails. Merely requiring all four TLV kind bits somewhere in a checksummed record accepted partial, reordered or cross-CPU-mismatched evidence as complete. Because capture enumerates CPUs densely from zero, sequence validation proves exactly one pair for each captured CPU without allocation or a platform-count query.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 407, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
