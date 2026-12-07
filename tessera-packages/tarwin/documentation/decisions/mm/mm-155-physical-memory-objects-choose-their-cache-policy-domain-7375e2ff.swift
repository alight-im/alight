import DocKit

/// DocKit conversion of `MM-155` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-155 — Physical memory objects choose their cache-policy domain from their declared physical…", path: "tarwin/decisions/mm/mm-155-physical-memory-objects-choose-their-cache-policy-domain-7375e2ff")
enum DecisionMM155PhysicalMemoryObjectsChooseTheirCache7375E2FF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Physical memory objects choose their cache-policy domain from their declared physical use: MMIO starts device-only and may never become write-back, while firmware tables are reserved RAM, start write-back and may use ordinary RAM cache policies.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.3 defines physical objects as either device memory (`MmioRange`) or reserved RAM (firmware tables). Treating both as MMIO made firmware tables uncached/device memory and forbade the architecturally normal write-back attribute, while treating reserved RAM as device memory also falsified `isDeviceMemory` composition evidence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1244, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
