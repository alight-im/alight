import DocKit

/// DocKit conversion of `DV-090` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-090 — Wired PCI interrupts on an ACPI machine are routed by…", path: "tarwin/decisions/dv/dv-090-wired-pci-interrupts-on-an-acpi-machine-are-0e0e993b")
enum DecisionDV090WiredPciInterruptsOnAnAcpi0E0E993B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Wired PCI interrupts on an ACPI machine are routed by `AcpiInterpreter.interruptRouting(of:)`, which evaluates one bridge's `_PRT` into a table indexed by device number and pin. `selectInterruptModel` runs `\_PIC` first when the machine has it. An entry whose source is zero names a global system interrupt directly and is reported level-triggered, active low and shared; an entry whose source is an interrupt link device reports the interrupt at the entry's index in that link's current setting (`_CRS`), with the trigger, polarity and sharing the link states, and each link is read once per table. A link that is disabled or set to no interrupt yields a route without an interrupt: the kernel does not program links (`_PRS`/`_SRS`), so such a function has no wired interrupt and needs message-signalled interrupts. The function half of an entry's address is ignored (a `_PRT` entry covers every function of the device), the first entry for a pin holds, and a malformed entry, a source that is not a device, or an index past the link's interrupts fails the whole table. A bridge without `_PRT` returns nil and its functions' pins are presented upstream as `pciBridgePin` computes, `(pin + device) mod 4`. `SizeOf` now accepts a method invocation as its operand, as ACPICA does.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md §19.1 requires the registry to describe each device's resources, and §19.2 gives drivers their interrupts by slot, but neither says how a PCI function's interrupt pin becomes an interrupt number on ACPI firmware; `_PRT`, `\_PIC` and the bridge rotation are the ACPI 6.5 §6.2.13, §5.8.1 and PCI-to-PCI bridge §9.1 definitions. Accepting a table whole or not at all is the fail-closed choice: a wrong route delivers one device's interrupts to another driver. Leaving links unprogrammed keeps firmware's interrupt assignment, which in APIC mode is normally hardwired; choosing a setting from `_PRS` would need a machine-wide allocation policy the spec does not ask for, and every PCI Express function has message-signalled interrupts. The `SizeOf` change was found by the parity corpus for this work.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2361, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
