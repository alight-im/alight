import DocKit

/// DocKit conversion of `MM-231` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-231 — SharedVirtualAddressingTable carries a third fixed index, the process-wide chain: every…", path: "tarwin/decisions/mm/mm-231-sharedvirtualaddressingtable-carries-a-third-fixed-index-f7725841")
enum DecisionMM231SharedvirtualaddressingtableCarriesAThirdFixedIndexF7725841 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `SharedVirtualAddressingTable` carries a third fixed index, the process-wide chain: every active binding of one process across every device, hashed by the process identity alone, so memory revocation can enumerate exactly the `(device, pasid)` pairs whose translation caches must be invalidated beside the processors' own. `forEachActiveBinding(process:_:)` walks one bucket chain — never the table — and answers how many bindings it visited; the visitor runs under the caller's exclusion and may not bind or unbind.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.12 requires device page requests to be serviced "like CPU faults, with the same permissions": when memory revokes a translation (unmap, protect, copy-on-write, compression, swap or teardown) a device that keeps it would hold an access the processor no longer has, and a reclaimed frame could be written through a stale device translation while it serves another owner. The revocation path therefore needs every binding of the process, across devices; the existing indexes answer by device-and-PASID and by device-and-process, neither of which enumerates one process's devices. A third chain on the same fixed records keeps bind and unbind constant-time and makes the walk cost the process's own bindings rather than the binding table, as the performance rule requires. Tests `processWideEnumerationListsEveryBindingOfOneProcessAcrossDevices` and `processWideEnumerationCostsTheBucketChainNotTheTable`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2849, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
