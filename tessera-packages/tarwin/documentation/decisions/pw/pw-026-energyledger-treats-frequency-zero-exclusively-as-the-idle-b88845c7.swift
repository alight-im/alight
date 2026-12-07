import DocKit

/// DocKit conversion of `PW-026` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-026 — EnergyLedger treats frequency zero exclusively as the idle sentinel.", path: "tarwin/decisions/pw/pw-026-energyledger-treats-frequency-zero-exclusively-as-the-idle-b88845c7")
enum DecisionPW026EnergyledgerTreatsFrequencyZeroExclusivelyAsB88845C7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        EnergyLedger treats frequency zero exclusively as the idle sentinel. A dispatch report pairing a live process with zero hertz, or idle with a nonzero frequency, is invalid and leaves accounting untouched; unknown nonzero operating frequencies remain unmodelled time.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §26.5 requires runtime per frequency but does not define the dispatch boundary's idle representation. Zero cannot be a certified operating point, so accepting it as an unmodelled running frequency would erase CPU energy; making the idle/running pairing exact prevents malformed scheduler evidence from corrupting accounting.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1810, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
