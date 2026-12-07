import DocKit

/// DocKit conversion of `LD-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-009 — Apply imports from a caller-supplied, stable array of authorized resolved addresses in TLD1 record order.", path: "tarwin/decisions/ld/ld-009-apply-imports-from-a-caller-supplied-stable-array-91a79333")
enum DecisionLD009ApplyImportsFromACallerSupplied91A79333 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Apply imports from a caller-supplied, stable array of authorized resolved addresses in TLD1 record order. The plain applier refuses AArch64 function imports but permits data imports; the AArch64 applier stages signatures using a trusted process-key signer. Resolution and RIDL checks remain separate responsibilities.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 7.2 requires eager, checked binding but does not specify a loader-facing resolver interface. Separating resolution authority from checked writes avoids guessing link rules and permits atomic installation of the resolved slots.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 532, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
