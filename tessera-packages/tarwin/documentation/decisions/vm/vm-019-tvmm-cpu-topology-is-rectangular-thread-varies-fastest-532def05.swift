import DocKit

/// DocKit conversion of `VM-019` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-019 — tvmm CPU topology is rectangular: thread varies fastest, then core, then socket.", path: "tarwin/decisions/vm/vm-019-tvmm-cpu-topology-is-rectangular-thread-varies-fastest-532def05")
enum DecisionVM019TvmmCpuTopologyIsRectangularThread532DEF05 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        tvmm CPU topology is rectangular: thread varies fastest, then core, then socket. The host composer supplies a rectangular envelope inside the admissible execution set; the guest rectangle may narrow but never deepen its socket, core or hardware-thread dimensions. The guest geometry product is the machine's maximum CPU count, never exceeds the host admissible-CPU count or the architectural 512-vCPU limit, and boot CPUs are the lowest contiguous indexes so index zero remains the topology anchor through hot-plug and restore. Guest feature bits are exactly the configuration's selected subset of the host-wide common intersection; no host CPU identifier is copied into the guest. Architecture identifiers are derived deterministically: x64 packs thread/core/socket into APIC topology bit fields, aarch64 places them in MPIDR Aff0/Aff1/Aff2/Aff3 (setting the multithreading bit when threads per core exceeds one), and rv64 uses the flat virtual hart index. Representations that would alias or truncate a coordinate are refused.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.2 requires topology and features selected from the host but does not choose a virtual topology encoding. A bounded rectangular shape gives every index stable firmware, interrupt-controller and restore semantics without scanning host state in the device loop. Using the host-wide intersection rather than the creating CPU's features is required for correctness under migration or heterogeneous scheduling, while deriving virtual identifiers prevents host topology facts from becoming guest authority.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 329, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
