import DocKit

/// DocKit conversion of `PD-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-005 — Real-time clock devices hold UTC.", path: "tarwin/decisions/pd/pd-005-real-time-clock-devices-hold-utc-drivers-never-fc41d2fb")
enum DecisionPD005RealTimeClockDevicesHoldUtcFC41D2FB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Real-time clock devices hold UTC. Drivers never apply a time zone; the CMOS driver reads whatever BCD/binary and 12/24-hour encoding register B holds and writes back in the same encoding without changing it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §14.3 says only "wall-clock persistence". UTC is unambiguous across daylight-saving changes and is what the time service keeps; rewriting the firmware's encoding would break a dual-boot peer for no gain.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2155, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
