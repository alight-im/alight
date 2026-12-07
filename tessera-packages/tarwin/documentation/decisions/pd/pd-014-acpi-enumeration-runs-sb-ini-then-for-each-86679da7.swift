import DocKit

/// DocKit conversion of `PD-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-014 — ACPI enumeration runs \\_SB._INI, then for each device _STA and, when present, _INI…", path: "tarwin/decisions/pd/pd-014-acpi-enumeration-runs-sb-ini-then-for-each-86679da7")
enum DecisionPD014AcpiEnumerationRunsSbIniThen86679DA7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        ACPI enumeration runs `\_SB._INI`, then for each device `_STA` and, when present, `_INI` before its children; a device that is neither present nor functioning hides its subtree; a device whose `_STA` or `_HID` cannot be evaluated is left out with its subtree and reported. Only devices with `_HID` become platform nodes; `_ADR`-only devices are returned separately for their bus driver. `_OSI` answers only what the host claims and `\_OS` reads "Microsoft Windows NT".
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        ACPI 6.4 section 6.5.1 defines this initialization order and `_STA` rule; firmware commonly sets the variables `_STA` reads in `_INI`. A device the tables cannot describe is safer absent than bound with guessed resources. `_ADR` devices sit on discoverable buses (DeviceKit.md section 10.4 covers only the others). The `_OS` string is the value firmware is tested against.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2330, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
