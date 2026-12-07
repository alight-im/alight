import DocKit

/// DocKit conversion of `PW-079` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-079 — acpiPerformanceStates refuses the whole read rather than reading in part: processors as…", path: "tarwin/decisions/pw/pw-079-acpiperformancestates-refuses-the-whole-read-rather-than-a877a5b1")
enum DecisionPW079AcpiperformancestatesRefusesTheWholeReadRatherA877A5B1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `acpiPerformanceStates` refuses the whole read rather than reading in part: `processors` as PW-067; `evaluation` for an object whose method fails; `malformedTable` for a `_PSS` that is empty, has a state that is not six 32-bit integers, a zero frequency or one frequency twice, a `_PSS` without a `_PCT` of two register descriptors, a `_PSD` that is not one five-entry revision 0 package with a defined coordination type and a nonzero count, domains whose processors disagree, and a `_CPC` of an unknown revision, a wrong entry count, an entry that is neither a 32-bit integer nor a register descriptor, a missing required entry or levels out of order; `capacity` when the pinned tables are too small; `invalidTable` when `CPUEnergyModelSet` would not take the result.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The same fail-closed rule as PW-067 and PW-074: a table read in part would have the ledger charge some frequencies and not others, or form a cluster from half a domain. Two states of one frequency cannot both be the power of that frequency, and choosing one would be a guess. Measured on 256 and 4,096 processors: the read is proportional to the namespace plus the processors.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1863, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
