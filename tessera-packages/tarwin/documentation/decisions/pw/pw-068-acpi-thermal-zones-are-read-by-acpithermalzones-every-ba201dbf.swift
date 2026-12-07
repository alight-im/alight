import DocKit

/// DocKit conversion of `PW-068` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-068 — ACPI thermal zones are read by acpiThermalZones: every ThermalZone object in the…", path: "tarwin/decisions/pw/pw-068-acpi-thermal-zones-are-read-by-acpithermalzones-every-ba201dbf")
enum DecisionPW068AcpiThermalZonesAreReadByBA201DBF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        ACPI thermal zones are read by `acpiThermalZones`: every `ThermalZone` object in the namespace, in tree order, is handed to the board with its trips in the order `_CRT` (critical), `_HOT` (hot), `_PSV` (passive), `_AC0`…`_AC9` (active), each a 32-bit integer of tenths of a kelvin converted by `ThermalTrip(kind:deciKelvin:)`, and with `_TZP` (tenths of a second) as milliseconds, zero when the zone reports by Notify alone. Only the zone's own objects count, not a same-named object of an enclosing scope. A zone without its own `_TMP`, a trip or period of another type or range, or a method that fails refuses the whole read. `acpiThermalTemperature` evaluates the zone's `_TMP` to millidegrees Celsius and gives no sample when it fails. Cooling-device lists (`_PSL`, `_ALx`), `_TC1`/`_TC2`/`_TSP` and `_SCP` are not read.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §26.4 takes zones from firmware tables and applies its own band policy to them, so the trips and the reading are what the policy needs; the firmware's passive-cooling equation and fan lists describe a policy §26.4 replaces. A missing sample leaves the zone stale, which `ThermalZones` already treats as incomplete rather than cool.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1852, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
