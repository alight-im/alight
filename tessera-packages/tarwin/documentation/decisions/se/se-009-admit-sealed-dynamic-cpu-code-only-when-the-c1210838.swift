import DocKit

/// DocKit conversion of `SE-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-009 — Admit sealed dynamic CPU code only when the object was sealed through the process…", path: "tarwin/decisions/se/se-009-admit-sealed-dynamic-cpu-code-only-when-the-c1210838")
enum DecisionSE009AdmitSealedDynamicCpuCodeOnlyC1210838 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Admit sealed dynamic CPU code only when the object was sealed through the process holding the compile-service role, the device-key signature is valid on this device, and the target process's effective signed entitlements include `tessera.tir.dynamic`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 25.3 and 25.4 state each boundary separately. Requiring all three at the kernel admission point is the narrow conjunction: compile-service provenance does not itself grant a target the dynamic-TIR entitlement, and an entitlement does not bypass device-local code authentication.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 507, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
