import DocKit

/// DocKit conversion of `PW-029` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-029 — A zone's Fair, Serious and Critical thresholds are derived from its firmware trip table as follows.", path: "tarwin/decisions/pw/pw-029-a-zone-s-fair-serious-and-critical-thresholds-e5df851e")
enum DecisionPW029AZoneSFairSeriousAndE5DF851E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A zone's Fair, Serious and Critical thresholds are derived from its firmware trip table as follows. Critical is the lowest `critical` trip; a table without one uses its lowest `hot` trip; a table with neither uses its highest trip of any kind. Serious is the lowest `hot` trip strictly below Critical, otherwise Critical less a board-supplied margin. Fair is the lowest `passive` trip strictly below Serious, otherwise Serious less a board-supplied margin. `active` (fan) trips never set Fair or Serious. A table that is empty, holds a temperature below absolute zero, or derives a threshold below absolute zero yields no zone. ACPI temperatures are read as tenths of a kelvin. A zone's freshness window is its firmware polling period times a board-supplied count of tolerated missed polls; a polling period of zero means the zone reports by event and its samples do not age out. The margins and the missed-poll count have no kernel default.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §14.2 says trip points come from firmware and Tarwin §26.4 names four thermal states, but neither says how ACPI or devicetree trip kinds map onto the states. Firmware `critical` is the shutdown point and `passive` is the firmware's own start-throttling point, so they bound the scale; taking the lowest trip of a kind and the fallback order above always errs toward throttling earlier, which is the safe direction. Fan trips are excluded because starting a fan is not a reason to cap frequency. Refusing impossible tables keeps a firmware error from registering a zone that can never report Critical.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1813, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
