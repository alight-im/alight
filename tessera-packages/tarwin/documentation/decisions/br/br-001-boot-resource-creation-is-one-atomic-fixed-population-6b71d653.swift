import DocKit

/// DocKit conversion of `BR-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BR-001 — Boot resource creation is one atomic fixed-population edge.", path: "tarwin/decisions/br/br-001-boot-resource-creation-is-one-atomic-fixed-population-6b71d653")
enum DecisionBR001BootResourceCreationIsOneAtomic6B71D653 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Boot resource creation is one atomic fixed-population edge. `BootResources.create` constructs the ten Resource object headers in kind-number order, registers each exact never-reused identity, seals the directory only after all ten exist and, on refusal, destroys and unregisters precisely the objects it made in reverse order while leaving pre-existing registrations untouched.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §9.4 requires the kernel to create the privileged resources at boot before giving them to tessera.init. The registry previously supplied only empty caller storage and authority checks, so every composition either had no resource population or had to hand-wire ten fallible object creations with partial-registration rollback. Fixed raw-value order makes the operation independent of object and job population; rollback belongs in the object package because only there can construction, exact identity registration and reverse-order destruction be kept total without allocation or hidden object ownership. Tests: `BootResourceTests` atomic publication, exact rollback and identity-exhaustion cases; scale: fixed-population benchmark.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 70, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
