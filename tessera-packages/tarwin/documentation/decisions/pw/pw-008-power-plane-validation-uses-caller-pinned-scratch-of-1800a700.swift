import DocKit

/// DocKit conversion of `PW-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-008 — Power-plane validation uses caller-pinned scratch of two Int words per node plus one…", path: "tarwin/decisions/pw/pw-008-power-plane-validation-uses-caller-pinned-scratch-of-1800a700")
enum DecisionPW008PowerPlaneValidationUsesCallerPinned1800A700 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Power-plane validation uses caller-pinned scratch of two Int words per node plus one per edge and writes the dependent-before-provider order into separate caller-pinned storage that remains immutable for the controller's lifetime. Validation refuses negative or out-of-range endpoints, cycles and arithmetic overflow before any device transition.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §26.3 fixes dependency ordering but not representation. The kernel profile forbids implicitly allocating collections, so the topological order cannot be an array owned by a convenience API; fixed scratch also makes denial happen before the first half-controlled device rather than after an allocation failure.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1102, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
