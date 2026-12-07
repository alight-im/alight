import DocKit

/// DocKit conversion of `AH-021` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-021 — Message-signalled vectors on the hosted machine are lines numbered after the wired ones…", path: "tarwin/decisions/ah/ah-021-message-signalled-vectors-on-the-hosted-machine-are-3b4c9292")
enum DecisionAH021MessageSignalledVectorsOnTheHosted3B4C9292 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Message-signalled vectors on the hosted machine are lines numbered after the wired ones (`HostedMachine(messageVectorCount:)`, `MessageVectors.swift`). `allocateMessageVectors(slot:count:target:)` takes them from one pool for a nonzero device-slot identity, all or nothing, unmasked and routed to one CPU; the vectors of one allocation need not be contiguous. `signalMessage(from:vector:)` delivers only when the signalling slot holds the vector and otherwise counts a blocked message, which is the hosted form of interrupt remapping. `routeMessageVector` moves a vector to another CPU; a delivery pending on the old CPU is delivered on the new one, and the same now holds for a wired line re-enabled toward another CPU. Releasing a vector drops a pending or in-service delivery, so its next holder receives nothing it did not signal. A message vector is an ordinary edge line: acknowledged, masked until `completeLine`, messages while masked collapsing into one.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.2 item 3 says MSI and MSI-X vectors are allocated per `DeviceSlot`, routed to the CPUs the driver's threads run on and remapped by the IOMMU; `tarwin-device` owns capability layout and vector indices and leaves the controller to supply remapped messages and routes. With remapping the device's message names a remapping entry, so contiguity is a property of the device's indices, not of CPU vectors, and a free list keeps allocation proportional to the count asked for (`MessageVectorBenchmarks`). Checking the holder at the signal is what a remapping table's source check does. A stale pending bit is told apart by a per-line posted flag rather than by searching CPUs at release.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2029, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
