import DocKit

/// DocKit conversion of `AH-063` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-063 — Section 32 limits a system to 64 NUMA nodes and no section says how the kernel learns…", path: "tarwin/decisions/ah/ah-063-section-32-limits-a-system-to-64-numa-b80685b6")
enum DecisionAH063Section32LimitsASystemToB80685B6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Section 32 limits a system to 64 NUMA nodes and no section says how the kernel learns them or what a hosted machine has. `HostedMachine.installMemoryNodes` (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/MemoryNodes.swift`) gives a machine its nodes once: a `HostedMemoryNodeTopology` of 1 to 64 nodes, each with its CPUs and its ranges of physical memory (a node may have only one of the two), and a distance from every node to every other in the unit ACPI's SLIT and the device tree's `numa-distance-map-v1` share (10 from a node to itself, more than 10 to any other, 255 unreachable; the two directions may differ). Every CPU of the machine is in exactly one node and no memory is in two. A machine never given nodes is one node holding every CPU and every address. `touchMemory(at:)` stands for the calling CPU's access and charges it the distance, counted per CPU as local accesses, remote accesses and total cost (`memoryAccessCounts`), which is how a test sees where a kernel's placement put the memory a CPU uses; an access to memory no node has, or to a node the CPU's cannot reach, does not happen. The firmware tables state the nodes only on a machine given them: the tree puts `numa-node-id` on each CPU and each `/memory` node and every ordered pair in `/distance-map`; the ACPI tables add an SRAT (a GICC affinity structure a CPU by processor UID, a memory affinity structure a range of the board's memory) and a SLIT. A board whose memory range does not lie whole in one node's memory has no tables, since they could not say whose it is.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2071, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
