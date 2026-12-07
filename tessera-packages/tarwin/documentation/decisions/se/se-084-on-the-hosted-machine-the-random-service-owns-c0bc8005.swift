import DocKit

/// DocKit conversion of `SE-084` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-084 — On the hosted machine the random service owns the machine-generation page when…", path: "tarwin/decisions/se/se-084-on-the-hosted-machine-the-random-service-owns-c0bc8005")
enum DecisionSE084OnTheHostedMachineTheRandomC0BC8005 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        On the hosted machine the random service owns the machine-generation page when constructed with `generationPageBytes`: one naturally aligned host page is allocated, initialized through `RandomGenerationPageWriter`, and publishes the boot generation before the service is exposed. `HostedKernelRandom` serializes the page with the generator under the same lock; a restore report or loss of the generation witness invalidates the page before the trusted generation state changes, and the replacement identity is published only after a fresh checked hardware sample has been mixed successfully for that identity. An ordinary reseed of the unchanged identity leaves the valid publication untouched, while publication or invalidation failure is latched as a machine failure: reseed reports failure and no later seed leaves the service merely because the cryptographic generator still has budget. `mapGenerationPage` maps that backing only into an address space of the same hosted machine, only at the canonical shared-page address returned by `RandomGenerationPageReader.address`, only read-only and only when the space uses the same page size; a wrong machine, size or occupied address changes nothing. The service must outlive every mapping.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 10.4 and 31 require every process to check the machine-generation page and require a restored virtual machine to produce no output until fresh entropy is mixed, but do not fix how the machine half orders page publication against the generator and its entropy service. If the page changed only after the generator transition, already seeded threads could keep drawing through the restore window; if it republished before fresh entropy was accepted, a process could reseed from state a snapshot copy also possesses. Keeping both transitions under the generator lock makes the ordering exact without adding a sleep or scan, while leaving an unchanged publication in place avoids denying every draw during routine entropy refresh. Tests: `HostedRandomTests` generation-page rows; placement coverage in `GenerationPageTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 166, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
