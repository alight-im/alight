import DocKit

/// DocKit conversion of `GP-034` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-034 — A serial presentation queue names its exact operation authority at construction.", path: "tarwin/decisions/gp/gp-034-a-serial-presentation-queue-names-its-exact-operation-0144d89f")
enum DecisionGP034ASerialPresentationQueueNamesIts0144D89F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A serial presentation queue names its exact operation authority at construction. That authority must include render; a low-latency presentation queue adds lowLatencyPresent, and protected presentation adds protected. Construction and every presentation resolve the context ticket through the live `GpuContextRegistry`, match the process, adapter, device and slot epoch, and repeat the executable/job entitlement intersection. The queue stores only the ticket and identity facts, never a copied context proof as continuing authority. Completion and CPU charging of work already admitted do not repeat entitlement admission because they are drain operations needed to finish or fail the outstanding frame explicitly.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Ember.md sections 14, 21 and 32 require queue operation authority, work-interval deadlines and denial of queue use when the kernel entitlement query denies the class, but do not specify where presentation queue authority is composed. Resolving through the registry on every admission closes the copied-proof and retired-generation holes without scanning unrelated contexts; storing only identity facts preserves constant-time fixed storage. Requiring render for presentation follows the scanout/blit usage authority of section 9, while leaving protected presentation additive. Once work is admitted, entitlement loss must not leave its timeline indeterminate, so drain operations remain available while all new presentation stops.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1307, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
