import DocKit

/// DocKit conversion of `MM-239` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-239 — TarwinMMVirt treats transparent large pages as a publication merge hint proved from…", path: "tarwin/decisions/mm/mm-239-tarwinmmvirt-treats-transparent-large-pages-as-a-20804153")
enum DecisionMM239TarwinmmvirtTreatsTransparentLargePagesAs20804153 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TarwinMMVirt treats transparent large pages as a publication merge hint proved from memory-owner evidence, never as a widening of the faulted base page's ownership operation. A device PRI/ATS request must carry an exact page-table-binding snapshot naming its consumer, and backing completions must report whether memory tags survived restoration or copying; a compressed or swapped tagged page whose completion drops tag state is a backing failure, not a mapping resolution.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.5 requires large-page use and memory-tag resolution, and section 13.12 requires device faults to follow CPU permissions, but the spec does not define the interface by which three separate authorities prove those facts. Keeping population evidence in the memory owner, binding evidence in the SVA owner, and tag state in backing completion preserves those ownership boundaries while making every one explicit at the fault coordination point. Tests: `VirtFaultPlanTests.testLargePageEvidenceProducesOnlyAMergeHintForEligibleBacking`, `testDeviceRequestMustNameItsExactPageTableBinding`, and `VirtFaultDirectorTests.testCompressedTaggedMemoryMustReturnWithItsTagsPreserved`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2989, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
