import DocKit

/// DocKit conversion of `PD-097` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-097 — The UCSI mailbox is reached through UCSIMailbox (bytes at an offset, plus the two…", path: "tarwin/decisions/pd/pd-097-the-ucsi-mailbox-is-reached-through-ucsimailbox-bytes-eb70020e")
enum DecisionPD097TheUcsiMailboxIsReachedThroughEB70020E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        The UCSI mailbox is reached through `UCSIMailbox` (bytes at an offset, plus the two actions of the ACPI `_DSM` with UUID 6f8398c2-7ca4-11e4-ad36-631042b5008f: function 1 after a command was written, function 2 before the mailbox is read), so the controller logic does not depend on ACPI. `ACPIUCSIMailbox` (`UsbTypeCFirmware`) evaluates the `_DSM` on the platform's AML interpreter with revision 1 and refuses a device whose function 0 does not report functions 1 and 2; the mailbox memory is the first memory range of the device's `_CRS`, mapped by the driver process (`UCSIMailboxMemory`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2593, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
