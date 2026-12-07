import DocKit

/// DocKit conversion of `AH-084` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-084 — The hosted NVMe controller implements Format NVM for the controller's one 4 KiB no-metadata format.", path: "tarwin/decisions/ah/ah-084-the-hosted-nvme-controller-implements-format-nvm-for-2b4a8de7")
enum DecisionAH084TheHostedNvmeControllerImplementsFormat2B4A8DE7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The hosted NVMe controller implements Format NVM for the controller's one 4 KiB no-metadata format. Formatting one namespace, or every namespace for NSID `0xFFFF_FFFF`, deallocates that namespace's sparse medium under all three secure-erase settings; other format numbers, metadata or protection-information settings, unsupported secure-erase values and nonzero reserved bits are invalid-field refusals that change nothing. The identify controller data advertises per-namespace formatting and cryptographic erase in FNA, but no volatile write cache: in this medium a completed write is already non-volatile, so flush still takes its time while having nothing cached to commit. Format cost follows the blocks the sparse medium actually holds, not namespace capacity.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 20.1 requires the block layer's writes, flushes, forced-unit-access writes and write-zeroes over NVMe, and section 5.2 names NVMe as a boot device, but neither specifies how a hosted controller formats or whether it has a volatile cache. The controller has exactly one LBA format and no metadata or protection information, so those selections cannot be implemented truthfully; deallocation is a valid erase because no later read can return old bytes. Advertising no volatile cache is the smallest hardware fact consistent with the medium's behavior, and it keeps flush conformance observable without inventing a power-loss-only cache state. Tests: `NVMeTests.testFormatErasesOneNamespaceAndAllNamespacesOnlyWhenValid`, `NVMeTests.testFormatCostDoesNotGrowWithNamespaceSize` and the identify assertions in `testIdentifyControllerReachesMemoryThroughDMA`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2933, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
