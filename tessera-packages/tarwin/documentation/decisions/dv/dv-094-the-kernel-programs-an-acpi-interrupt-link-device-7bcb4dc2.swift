import DocKit

/// DocKit conversion of `DV-094` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-094 — The kernel programs an ACPI interrupt link device only when firmware left it disabled…", path: "tarwin/decisions/dv/dv-094-the-kernel-programs-an-acpi-interrupt-link-device-7bcb4dc2")
enum DecisionDV094TheKernelProgramsAnAcpiInterrupt7BCB4DC2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel programs an ACPI interrupt link device only when firmware left it disabled and a `_PRT` the kernel routes names it (`interruptRouting(of:programming:)`). It gives the link, of the interrupts its `_PRS` offers, the one the fewest already-routed pins arrive on, the earliest offered among equals, counting the table's hardwired and already-enabled entries first and carrying the count across bridges. The `_SRS` argument is the chosen interrupt's own `_PRS` descriptor narrowed to that interrupt (an IRQ descriptor with one mask bit and its flag byte if it had one; an Extended Interrupt descriptor with the same flags and one number) and an end tag. The route is what `_CRS` reports afterwards; a link with no `_PRS` or `_SRS`, one that offers nothing and one still disabled after the setting deliver nothing. A link firmware enabled is never changed. The table is validated whole before any link is set; an entry naming an index other than 0 of a disabled link fails it. A link method that fails fails the routing, and links set before it stay set.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 19.1 has the kernel hold each device's resources, and a function behind a disabled link has no interrupt until someone sets the link; the kernel is the only party that sees every bridge's routing. Firmware's `_SRS` decodes the descriptor kind its own `_PRS` offers at fixed offsets, so answering in that form is what works on real tables. Reading `_CRS` back instead of trusting the request keeps the route true when firmware rounds or refuses a setting. Leaving enabled links alone avoids moving an interrupt a boot device is using. Balancing by pin count keeps shared level interrupts short without a table of device priorities; a setting already made cannot be undone transactionally because `_DIS` does not restore whatever state firmware had before.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2404, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
