import DocKit

/// DocKit conversion of `GP-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-004 — Doorbell designations are validated once into a caller-owned, strictly sorted…", path: "tarwin/decisions/gp/gp-004-doorbell-designations-are-validated-once-into-a-caller-f6f8d21f")
enum DecisionGP004DoorbellDesignationsAreValidatedOnceIntoF6F8D21F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Doorbell designations are validated once into a caller-owned, strictly sorted `DoorbellPageSet`; grants binary-search that read-only slot metadata. Misaligned, overlapping, duplicate, out-of-aperture or unsorted storage fails slot binding, and a grant carries only the resolved process, page and slot epoch to the platform mapping hook.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 22.3 limits grants to driver-designated doorbell pages but does not define the lookup representation. Validating fixed slot metadata before publication avoids trusting client input or allocating in the grant path, while binary search keeps each grant from scanning unrelated doorbells in a large aperture.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1277, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
