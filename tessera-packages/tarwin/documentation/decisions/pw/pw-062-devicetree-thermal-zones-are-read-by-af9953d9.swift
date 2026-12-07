import DocKit

/// DocKit conversion of `PW-062` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-062 — Devicetree thermal zones are read by deviceTreeThermalZones from /thermal-zones: each…", path: "tarwin/decisions/pw/pw-062-devicetree-thermal-zones-are-read-by-af9953d9")
enum DecisionPW062DevicetreeThermalZonesAreReadByAF9953D9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Devicetree thermal zones are read by `deviceTreeThermalZones` from `/thermal-zones`: each enabled zone is handed to the board with its trips (`temperature` as a signed cell of millidegrees, `type` one of `active`, `passive`, `hot`, `critical`), its two polling periods and the handle and first specifier cell of its one sensor. A zone or trip that cannot be read refuses the whole read rather than being left out. Which zone is the skin zone is the board's knowledge (it tells zones apart by node name); cooling maps are not read.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §26.4 rule 1 takes zones from firmware tables. A zone silently dropped is heat the policy never sees, so the read fails closed like a missing sample does. The tree has no notion of skin temperature (§26.4 rule 3), and the policy's actuators are the scheduler's frequency ceilings and class limits (PW-001), not the tree's cooling devices.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1846, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
