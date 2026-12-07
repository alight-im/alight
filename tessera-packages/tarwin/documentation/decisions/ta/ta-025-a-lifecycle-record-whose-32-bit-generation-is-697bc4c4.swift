import DocKit

/// DocKit conversion of `TA-025` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TA-025 — A lifecycle record whose 32-bit generation is exhausted is retired rather than…", path: "tarwin/decisions/ta/ta-025-a-lifecycle-record-whose-32-bit-generation-is-697bc4c4")
enum DecisionTA025ALifecycleRecordWhose32Bit697BC4C4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A lifecycle record whose 32-bit generation is exhausted is retired rather than recycled: once generation `.max` is recycled the slot never reenters the free chain, so no later process can make a stale generationed token valid again. The capacity cost is exact and local to that slot.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Lifecycle tokens are the object-identity barrier TA-019 through TA-022 use to keep death attribution, deferred policy work and footprint accounting from hitting a recycled process slot. Wrapping the generation after 2^32 uses would eventually make an old token indistinguishable from the slot's new occupant, recreating exactly those wrong-process death and accounting races. HT-007 already established slot retirement as the fixed-storage answer when a finite name generation is exhausted; lifecycle uses the same fail-closed identity rule rather than treating generation reuse as acceptable because it is rare. Test: `LifecycleIndexTests.testExhaustedLifecycleGenerationRetiresSlotInsteadOfReusingIt`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 37, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
