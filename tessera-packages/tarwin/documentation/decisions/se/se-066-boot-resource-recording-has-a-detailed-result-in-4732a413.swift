import DocKit

/// DocKit conversion of `SE-066` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-066 — Boot resource recording has a detailed result in addition to the gated-writer outcome…", path: "tarwin/decisions/se/se-066-boot-resource-recording-has-a-detailed-result-in-4732a413")
enum DecisionSE066BootResourceRecordingHasADetailed4732A413 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Boot resource recording has a detailed result in addition to the gated-writer outcome: created, invalid input, sealed, duplicate kind or object, corrupt directory, or the exact gate failure. `KernelProtectedData` performs the detailed duplicate scan under the same protected-data store lock whose ordering the validating write re-checks inside the gate. Resource consumers resolve a kind to its object through `resourceObject`, which returns zero when the slot is empty or corrupt.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 9.4 makes resources kernel-created boot objects and section 25.2 protects their rights records, but does not define how boot code distinguishes a policy refusal from a hardware-alias failure or how a resource kind is resolved before a handle exists. Exact outcomes let boot fail or panic at the correct boundary without treating a corrupt protected page as a successful duplicate check; zero is never a kernel object identifier, so fail-closed lookup cannot grant authority.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 260, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
