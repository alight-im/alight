import DocKit

/// DocKit conversion of `PW-060` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-060 — Devicetree idle states are read by deviceTreeIdleStates (product TarwinPowerFirmware)…", path: "tarwin/decisions/pw/pw-060-devicetree-idle-states-are-read-by-devicetreeidlestates-ebc5d471")
enum DecisionPW060DevicetreeIdleStatesAreReadByEBC5D471 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Devicetree idle states are read by `deviceTreeIdleStates` (product `TarwinPowerFirmware`) from the nodes of `/cpus/idle-states` and each CPU's `cpu-idle-states` handles, in the firmware's order, into caller-pinned tables with no allocation. Arm nodes are `arm,idle-state` with `arm,psci-suspend-param` under an `idle-states` node whose `entry-method` is `psci`; RISC-V nodes are `riscv,idle-state` with `riscv,sbi-suspend-param`. A node of another binding is not a state, a disabled node is no state, and a CPU without the property has the architectural wait alone. Anything else is refused whole with a reason: a state missing a required time or its parameter, a property that is not one cell or is stated twice, two nodes with one handle, a handle that names no idle-state node, an entry method other than PSCI. `domain-idle-states` of PSCI's OS-initiated mode are not read: only platform-coordinated states are entered.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §26.1 and PW-054 say where the states come from and not how a malformed table is treated. A table read partly would give the governor a state whose latency or parameter the firmware never stated, and a state entered with the wrong parameter may not come back; the board that gets a refusal still has the architectural wait. OS-initiated mode needs the kernel to track power-domain state across CPUs, which nothing else in §12.7 or §26 asks for.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1844, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
