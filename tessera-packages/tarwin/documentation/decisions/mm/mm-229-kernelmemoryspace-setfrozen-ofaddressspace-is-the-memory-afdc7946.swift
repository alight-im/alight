import DocKit

/// DocKit conversion of `MM-229` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-229 — KernelMemorySpace.setFrozen(_:ofAddressSpace:) is the memory composition boundary for…", path: "tarwin/decisions/mm/mm-229-kernelmemoryspace-setfrozen-ofaddressspace-is-the-memory-afdc7946")
enum DecisionMM229KernelmemoryspaceSetfrozenOfaddressspaceIsTheMemoryAFDC7946 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelMemorySpace.setFrozen(_:ofAddressSpace:)` is the memory composition boundary for §11.1 freeze/thaw memory ordering. The job layer names the process by the boot-local address-space name it was created over; the memory space validates generation and liveness, takes the memory lock, and forwards the change to that one `UserAddressSpace`. The method answers the number of resident frames whose first-in-line mark changed, nil for a zero, malformed, stale or dead name, and nil when the caller cannot sleep.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 11.1 makes frozen processes first in line for memory reclamation and section 13.10 makes reclamation memory-owned, but neither says how job state reaches the memory composition. The address-space name is the same stable process-memory identity the process composition already receives, so no second process lookup or memory-specific identifier is invented. Serializing the operation with faults, mapping and reclamation prevents a freeze from racing reclamation state, while returning the changed-frame count makes idempotent refreezing and exact thaw behavior observable. `MemorySpaceTests.testFreezingAProcessMarksExactlyItsMappedResidentFramesAtTheKernelBoundary` covers valid, repeated, thawed, malformed and stale names; `MemorySpaceBenchmarkTests.testFreezingCostsTheProcessOwnMappingsNotOtherAddressSpaces` proves the operation is independent of unrelated address spaces.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2702, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
