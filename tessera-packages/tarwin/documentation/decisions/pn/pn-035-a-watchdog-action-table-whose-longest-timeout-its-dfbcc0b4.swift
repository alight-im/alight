import DocKit

/// DocKit conversion of `PN-035` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-035 — A Watchdog Action Table whose longest timeout (its timer period times its largest…", path: "tarwin/decisions/pn/pn-035-a-watchdog-action-table-whose-longest-timeout-its-dfbcc0b4")
enum DecisionPN035AWatchdogActionTableWhoseLongestDFBCC0B4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A Watchdog Action Table whose longest timeout (its timer period times its largest count) is more nanoseconds than 64 bits hold is refused when it is read (`unrepresentableRange`).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Firmware chooses both factors, and every timeout the kernel asks for is compared against that range. A range that cannot be stated would have to be clamped to a value the hardware does not have, or computed with an overflow that traps in the kernel; a table like that describes no chipset in use (the range would exceed five centuries), so it is treated as the damage it almost certainly is, as in PN-025.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2799, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
