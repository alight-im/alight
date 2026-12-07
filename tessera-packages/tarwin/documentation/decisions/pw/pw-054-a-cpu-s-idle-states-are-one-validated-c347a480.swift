import DocKit

/// DocKit conversion of `PW-054` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-054 — A CPU's idle states are one validated table per CPU (CPUIdleStateSet), in firmware…", path: "tarwin/decisions/pw/pw-054-a-cpu-s-idle-states-are-one-validated-c347a480")
enum DecisionPW054ACpuSIdleStatesAreC347A480 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A CPU's idle states are one validated table per CPU (`CPUIdleStateSet`), in firmware order, shallowest first, built from devicetree `idle-states` nodes, ACPI `_LPI` entries or ACPI `_CST` entries. A devicetree CPU's table starts with the architectural wait state (WFI), which no node describes. The first state of every CPU must keep processor context and the local timer; two states of one CPU with the same entry method refuse the table. A disabled `_LPI` entry is not a state.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §26.1 says "CPUs in their deepest idle state" and §12.7 "the idle governor chooses CPU idle states"; neither says where the states come from. §12.6 already takes the capacity and energy model from ACPI and the device tree, so the idle states come from the same tables. A CPU with no state it can always enter would have nothing to do when a deeper state is not allowed, and two states with one entry method cannot be told apart at entry.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1838, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
