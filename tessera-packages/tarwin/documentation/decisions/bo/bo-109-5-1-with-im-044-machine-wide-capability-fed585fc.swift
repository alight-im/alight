import DocKit

/// DocKit conversion of `BO-109` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-109 — §5.1 with IM-044: machine-wide capability evidence is ProcessorCapabilityReduction over…", path: "tarwin/decisions/bo/bo-109-5-1-with-im-044-machine-wide-capability-fed585fc")
enum DecisionBO10951WithIm044MachineFED585FC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        §5.1 with IM-044: machine-wide capability evidence is `ProcessorCapabilityReduction` over caller-pinned per-entry state, generic over a `MachineCapabilityEvidence` intersection. Each processor publishes its decoded optional-feature and address-width evidence exactly once before coming online; reports arrive in any order because intersection is associative and commutative, and the machine-wide answer is refused with exact missing-entry evidence until every firmware-inventory entry has reported. A second report for one entry is never a correction because that processor already runs with what it decoded, and scratch bytes outside the written encoding are corruption evidence. `BitsetCapabilityEvidence` is the plain form: feature bits survive only when every processor carries them and each address width narrows to the narrowest report, because a wider machine-wide width would name addresses at least one processor cannot represent.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 5.1 with IM-044 requires one machine-wide optional-feature and address-width answer, but does not state how per-processor evidence combines or when the answer may be trusted. Intersection is associative and commutative, so arrival order cannot change the result; refusing the machine-wide answer until every firmware-inventory entry has reported prevents a boot decision from depending on the processor that happened to report first, and treating repeated reports as corruption rather than correction preserves the one-shot publication contract. Tests: `ProcessorCapabilityTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 253, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
