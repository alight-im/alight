import DocKit

/// DocKit conversion of `PD-052` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-052 — ACPI thermal zones and fans are driven in user space by drivers/acpi-thermal under the…", path: "tarwin/decisions/pd/pd-052-acpi-thermal-zones-and-fans-are-driven-in-abe3ae30")
enum DecisionPD052AcpiThermalZonesAndFansAreABE3AE30 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        ACPI thermal zones and fans are driven in user space by `drivers/acpi-thermal` under the `Thermal` family (DeviceKit.md 14.2), whose implementation is either a zone (`ThermalZoneEndpoint`) or a cooling device (`CoolingDeviceEndpoint`). A thermal zone is not an ACPI device: the platform process publishes one node per `ThermalZone` object of the namespace, wherever it is declared, with the property `acpi.object = "ThermalZone"` (which the zone driver matches), `acpi.path`, and the namespace path as its bus-local address. The node has no device slot; the drivers' environment (`ACPIThermalEnvironment`) is keyed by node. The driver reads `_TMP`, `_CRT`, `_HOT`, `_PSV`, `_AC0`–`_AC9`, `_ALx` and `_TZP`, in millidegrees Celsius with the kernel's conversion (`tenths × 100 − 273150`). It does not act on `_CRT`, `_HOT` or `_PSV` and does not implement `_PSL`, `_TC1`, `_TC2`, `_TSP`, `_SCP`, `_ART` or `_TRT`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md 6.4 lists fans and thermal zones among the standard ACPI devices and 14.2 names the family but defines no operations. Tarwin.md 26.4 gives the kernel the thermal bands and the forced shutdown, and `tarwin-power` already reads the zones for that; doing passive cooling twice would have two policies fight over one processor, so user space keeps what the kernel does not do: readings for the system, and fans. `_SCP` chooses between active and passive preference, and there is no policy here to prefer.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2503, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
