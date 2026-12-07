import DocKit

/// DocKit conversion of `PD-051` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-051 — A bus check or device check (Notify 0, 1 or 4) on a device that was in the inventory…", path: "tarwin/decisions/pd/pd-051-a-bus-check-or-device-check-notify-0-e6cb9202")
enum DecisionPD051ABusCheckOrDeviceCheckE6CB9202 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A bus check or device check (`Notify` 0, 1 or 4) on a device that was in the inventory and still is after the platform has looked again is also reported as `PlatformChange.notified(path:value:)`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        PD-034 turned those values into inventory changes only. Firmware uses a device check on a battery bay when a battery is inserted or removed: the bay's node stays (`_STA` keeps bit 0), so there was no inventory change and the battery's driver was never told.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2502, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
