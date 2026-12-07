import DocKit

/// DocKit conversion of `PW-120` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-120 — A firmware zone's polling period is kept in ThermalPoll, fixed backing separate from…", path: "tarwin/decisions/pw/pw-120-a-firmware-zone-s-polling-period-is-kept-2130e986")
enum DecisionPW120AFirmwareZoneSPollingPeriod2130E986 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A firmware zone's polling period is kept in `ThermalPoll`, fixed backing separate from `ThermalZones`: one caller-supplied first due instant, then Boot-time period boundaries serviced in bounded batches. Missed periods coalesce to one current sample and the entry is rearmed at the next future boundary before the batch continues. A failed sensor read keeps the entry and leaves the old sample to go stale; a zone that refuses the record, or whose next boundary cannot be represented, loses its poll entry. Sensor-driver zones have no poll entry because their drivers report samples directly.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §26.4 rule 1 requires thermal zones from firmware tables and sensor drivers, and the firmware decoders expose polling periods, but the spec does not say how those periods become samples. Coalescing missed periods is the only bounded behavior after sleep or a late timer; immediate/early first sampling is left to the composition through `firstDue` because boot knows when the sensor channel is ready. Dropping an entry whose zone no longer accepts records prevents a removed hot-plug zone from being read forever, while keeping a failed read fail-closed through the registry's existing freshness rule.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2878, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
