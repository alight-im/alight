import DocKit

/// DocKit conversion of `PW-121` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-121 — ThermalPoll.registerFirmwareZone is the boot path's atomic firmware-zone composition…", path: "tarwin/decisions/pw/pw-121-thermalpoll-registerfirmwarezone-is-the-boot-path-s-atomic-2998c489")
enum DecisionPW121ThermalpollRegisterfirmwarezoneIsTheBootPath2998C489 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `ThermalPoll.registerFirmwareZone` is the boot path's atomic firmware-zone composition: it derives thresholds from the trip table, turns the firmware millisecond polling period into Boot-time nanoseconds, makes freshness span the board's chosen number of missed periods, registers the zone, and installs its poll entry. Firmware's zero polling period means an event-driven zone: no poll entry and no age-out. If the fixed poll table is full after the zone registration, that zone is removed again, so a firmware zone never exists without the sampling arrangement its table requires.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §26.4 rule 1 says thermal zones come from firmware tables, and the firmware decoders expose trips and polling periods, but it does not say how boot keeps the zone registry and poll registry consistent. A single operation is the only shape that cannot leave a half-registered zone between two fixed-capacity tables. Zero is the firmware encoding for event rather than periodic reporting, not a zero-length deadline; treating it as a deadline would make the poll path unbounded. The board still chooses how many missed periods freshness tolerates because the tables state sampling frequency, not the safety margin.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2879, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
