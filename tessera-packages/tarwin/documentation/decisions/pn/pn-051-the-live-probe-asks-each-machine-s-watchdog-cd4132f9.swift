import DocKit

/// DocKit conversion of `PN-051` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-051 — The live probe asks each machine's watchdog driver for the previous boot's reset indication on every boot.", path: "tarwin/decisions/pn/pn-051-the-live-probe-asks-each-machine-s-watchdog-cd4132f9")
enum DecisionPN051TheLiveProbeAsksEachMachineCD4132F9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The live probe asks each machine's watchdog driver for the previous boot's reset indication on every boot. On the boot after the watchdog's reset the answer is what the machine states its hardware keeps (`watchdogKeepsResetIndication`): yes on q35 (the chipset's second-timeout status) and on `virt` (the 6300ESB's timed-out bit), no on sbsa-ref, where the reset clears the generic watchdog's control frame with everything else. A second question on the same boot, and the question on every boot that followed power-on or a panic's reset, must answer no.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        PN-026 and PN-027 had run against model registers only. Whether an indication survives is a property of the reset domain the watchdog sits in, so it is stated per machine and checked both ways: a driver that reported a reset on sbsa-ref, or after a panic, would send support looking for a hang that did not happen.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2815, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
