import DocKit

/// DocKit conversion of `PW-099` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-099 — The rv64 frequency port (RvPerformancePort) writes the SBI CPPC registers firmware's…", path: "tarwin/decisions/pw/pw-099-the-rv64-frequency-port-rvperformanceport-writes-the-sbi-12f83799")
enum DecisionPW099TheRv64FrequencyPortRvperformanceportWrites12F83799 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The rv64 frequency port (`RvPerformancePort`) writes the SBI CPPC registers firmware's `_CPC` names with functional-fixed-hardware type 1, after probing each once; a register firmware does not have, a control and status register (type 2) and a field that does not start at bit 0 are not admitted. The two SBI calls are this package's own assembly (`TarwinPowerPortsRv64Asm`), as HLT is for x64 (PW-095). On every architecture the maximum level is written before the desired level.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        SBI CPPC is the only supervisor-mode way to a hart's performance request, and `tarwin-arch-rv64` exports named firmware services, not a general call; the two routines are four instructions each and stay beside their only caller. The type 2 registers are the read-only feedback counters. Writing the limit first means that if the second write is refused the CPU is left capped rather than above its cap, which is the safe side for a thermal ceiling.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1883, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
