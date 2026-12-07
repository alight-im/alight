import DocKit

/// DocKit conversion of `LD-121` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-121 — Execution admission returns the image's kernel entitlements with it…", path: "tarwin/decisions/ld/ld-121-execution-admission-returns-the-image-s-kernel-671ea93b")
enum DecisionLD121ExecutionAdmissionReturnsTheImageS671EA93B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Execution admission returns the image's kernel entitlements with it: `LoaderExecutionAdmission.admitted(InspectedImage, KernelEntitlements)`, derived by `admittedKernelEntitlements` (`tarwin-loader/Sources/TarwinLoader/EntitlementPolicy.swift`) from the signed note 3 after it is held to the signer's authorized policy and to its note 7 profile (SE-054). A note naming an entitlement its profile may not carry is `entitlementsNotAuthorized`, on both the diagnosing and the image-or-nil admission paths.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 9.5 intersects "the executable's entitlements" with the job ceiling but no interface carried them out of the loader, so callers took the word from their own context. Returning the mask from the one function that authenticated the note leaves no other source for it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1641, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
