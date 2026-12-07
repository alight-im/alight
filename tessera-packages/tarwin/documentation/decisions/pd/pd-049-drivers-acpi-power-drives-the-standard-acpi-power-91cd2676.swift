import DocKit

/// DocKit conversion of `PD-049` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-049 — drivers/acpi-power drives the standard ACPI power devices of DeviceKit.md 6.4: PNP0C0A…", path: "tarwin/decisions/pd/pd-049-drivers-acpi-power-drives-the-standard-acpi-power-91cd2676")
enum DecisionPD049DriversAcpiPowerDrivesTheStandard91CD2676 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `drivers/acpi-power` drives the standard ACPI power devices of DeviceKit.md 6.4: `PNP0C0A` (family `Battery`), `ACPI0003` (family `Charger`), `PNP0C0D` (the lid, under family `Sensors` as `LidSwitchEndpoint`) and `PNP0C0C`/`PNP0C0E` (the power and sleep buttons, family `Input`). A driver evaluates its device's control methods through `ACPIDeviceMethods`, which its process supplies for the device of its slot and which returns integers, strings, buffers and packages; it does not use the kernel's firmware call of the slot. Each driver holds one reading, replaced when firmware notifies the device, on resume and when a client asks; a reading equal to the one held keeps its generation and signals nobody. A failed evaluation makes the reading unknown and the next one reads everything. Notifications while suspended run no firmware; the device is read in full on resume. The battery reads `_BIX`, falling back to `_BIF` when `_BIX` is absent or malformed, only at start, on a notification other than 0x80, and whenever the bay was last seen empty; `_BST` on every reading. Capacities in milliampere-hours are converted to milliwatt-hours at the design voltage, so that they do not move with the load, and rates between milliwatts and milliamperes at the present voltage (the design voltage where that is unknown); 0xFFFFFFFF is unknown, a rate with the top bit set is taken as its magnitude, and the charge state uses the `PowerInfo` numbering (LibTessera.md 18.1): neither charging nor discharging is Full at or above the last full charge and NotCharging below it. `setAlert(atPercent:)` sets `_BTP` to that share of the last full charge and sets it again on each reading. The adapter reports only `_PSR`; a charge limit is refused as unsupported.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md 6.4 says platform glue enumerates the standard ACPI devices and 14.1 names the families without saying what an ACPI battery's driver reads or when. The slot's firmware call carries at most sixteen integers, and `_BIX` returns strings and twenty elements, so the methods need a boundary that carries ACPI objects; the process that hosts the driver already has the namespace (PD-046 has the same shape). Reading on notification is what ACPI defines (`Notify` 0x80 and 0x81); polling would wake the embedded controller for nothing. Showing the last numbers of a battery that no longer answers would be a wrong reading, where unknown is a true one. Firmware differs in what it notifies when a battery is inserted, so an empty bay is not trusted to stay empty. `_BTP` is one-shot by definition (ACPI 6.4, 10.2.2.9). The lid is a switch, which `Sensors` is the nearest of the families of 10.3 to; an ACPI adapter has no control over charging.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2500, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
