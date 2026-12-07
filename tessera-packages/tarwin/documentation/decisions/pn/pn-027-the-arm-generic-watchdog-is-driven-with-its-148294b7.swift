import DocKit

/// DocKit conversion of `PN-027` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-027 — The Arm generic watchdog is driven with its offset set to half the timeout, rounded up…", path: "tarwin/decisions/pn/pn-027-the-arm-generic-watchdog-is-driven-with-its-148294b7")
enum DecisionPN027TheArmGenericWatchdogIsDriven148294B7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The Arm generic watchdog is driven with its offset set to half the timeout, rounded up, and its first expiry signal unused: the reset is the second expiry. The offset is written with the watchdog stopped. A frame whose architecture revision is neither the 32-bit-offset nor the 48-bit-offset one is refused, as is a timeout the offset cannot hold. Start, service and stop report what the enable bit reads back. A second-expiry signal found when the kernel takes the watchdog over is reported once as the previous boot's watchdog reset.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §30.2 item 1 names the Arm generic watchdog but not how its two-stage expiry maps onto one timeout. Using the second stage needs no interrupt handler, so a kernel that cannot take interrupts is still reset. An offset register of unknown width would make the reset time a guess. As with PN-026, the expiry signal is the only evidence a watchdog reset leaves.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2791, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
