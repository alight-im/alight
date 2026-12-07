import DocKit

/// DocKit conversion of `PD-053` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-053 — Active cooling: at temperature T, a device a zone names in _ALx lists is asked for…", path: "tarwin/decisions/pd/pd-053-active-cooling-at-temperature-t-a-device-a-ee4ddcbb")
enum DecisionPD053ActiveCoolingAtTemperatureTAEE4DDCBB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Active cooling: at temperature T, a device a zone names in `_ALx` lists is asked for nothing while T is below the coolest `_ACx` whose list holds it, and otherwise for `active(tripPoint, step, of)`: the number of the hottest such trip point with T at or above it, how many of the device's trip points are reached, and how many it has. Trip points are ordered by temperature, not number. There is no hysteresis. When the zone's temperature is unknown (firmware failed, or the zone's driver is gone while the zone remains), every device the zone was last known to name is asked for `maximum`. A device several zones name does the most any asks, compared as `step/of`. `ACPIThermalCooling` in the platform process holds this; it sets a fan only when its request changes and retries a fan that failed on the next change that concerns it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        ACPI 6.4 11.1.2 says a device of `_ALx` is on when the temperature is at or above `_ACx`, and defines no hysteresis: firmware that wants one moves its trip points and notifies (0x81), which is honoured. Unknown temperature must fail towards cooling, since the only cost is noise. Ordering by temperature makes the request monotonic in temperature even for firmware that numbers trip points wrongly.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2504, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
