import DocKit

/// DocKit conversion of `PN-028` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-028 — \"The SoC's\" watchdog is the Synopsys DesignWare APB watchdog, which SoCWatchdog drives…", path: "tarwin/decisions/pn/pn-028-the-soc-s-watchdog-is-the-synopsys-designware-7804c5f5")
enum DecisionPN028TheSocSWatchdogIsThe7804C5F5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        "The SoC's" watchdog is the Synopsys DesignWare APB watchdog, which `SoCWatchdog` drives after checking the block's component type. It selects the shortest of the sixteen periods that is not shorter than the timeout (the fixed table, or a firmware-described table for an instance built with its own; such an instance without a table is refused), sets the reset-on-expiry response, and where the response was fixed at build time to interrupt-then-reset counts the reset as two periods. It verifies the period, enable bit and response it reads back, and refuses to run with a period that would reset earlier than asked. An instance that cannot be disabled reports so on stop, which refuses suspend (PN-019).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §30.2 item 1 names no SoC. This block is the watchdog of most SoCs that lack an Arm generic watchdog, including the RISC-V ones, so one driver covers the third case. Its capabilities are fixed per instance; reading them back is the only way to know when the machine will actually be reset.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2792, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
