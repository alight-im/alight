import DocKit

/// DocKit conversion of `PN-025` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-025 — The x64 chipset watchdog is driven from the ACPI Watchdog Action Table: ChipsetWatchdog…", path: "tarwin/decisions/pn/pn-025-the-x64-chipset-watchdog-is-driven-from-the-c8068488")
enum DecisionPN025TheX64ChipsetWatchdogIsDrivenC8068488 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 chipset watchdog is driven from the ACPI Watchdog Action Table: `ChipsetWatchdog` validates the whole table (signature, length, checksum, enabled flag, count range, every instruction's operation, address space and access size) before touching a register, keeps the instructions grouped by action in table order, and refuses a table that lacks the reset, set-countdown or set-running action or contains anything it does not understand. Timeouts round up to whole counts. Where the table has query actions, start and stop believe the hardware's answer rather than the write.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §30.2 item 1 requires servicing "the chipset watchdog" without naming a chipset; the action table is the firmware's chipset-independent description. Firmware tables are untrusted input: performing a register write the driver only half understands could disable the watchdog silently, and a watchdog believed armed that is not is worse than none.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2789, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
