import DocKit

/// DocKit conversion of `PW-059` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-059 — The conformance guest's power.10000-cycles builds its idle table from what the…", path: "tarwin/decisions/pw/pw-059-the-conformance-guest-s-power-10000-cycles-builds-64dfbb83")
enum DecisionPW059TheConformanceGuestSPower1000064DFBB83 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The conformance guest's `power.10000-cycles` builds its idle table from what the machine's firmware answers, since the QEMU device trees carry no `idle-states` nodes: the architectural wait, then one retention state when PSCI is 0.2 or later (`CPU_SUSPEND` power state 0, with the format bit from `PSCI_FEATURES`) or when SBI is 0.3 or later and probes the hart state management extension (`hart_suspend` type 0). Its latencies are the board's and say only that an emulated processor enters and leaves at once. The guest states capabilities of no context restore and no timer but the processor's own, so the suspend state is that retention state where the firmware has it and the wait elsewhere: on QEMU 6.2 the retention state on aarch64, and the wait on x64 and on rv64, whose bundled firmware implements SBI 0.2 (under OpenSBI 1.4 the same image uses `hart_suspend`). A firmware refusal of the state fails the case; it is never silently replaced by the wait.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §26.1 says "CPUs in their deepest idle state". With one state per processor the case would show the wait and nothing about selection or firmware entry. Asking the firmware keeps the table honest on a machine whose tables are silent, and a refusal that fell back quietly would let the case pass without ever entering the state it reports.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1843, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
