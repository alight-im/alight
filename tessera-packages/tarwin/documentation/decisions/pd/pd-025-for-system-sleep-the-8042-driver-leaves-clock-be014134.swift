import DocKit

/// DocKit conversion of `PD-025` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-025 — For system sleep the 8042 driver leaves clock and interrupt on for the ports named as…", path: "tarwin/decisions/pd/pd-025-for-system-sleep-the-8042-driver-leaves-clock-be014134")
enum DecisionPD025ForSystemSleepThe8042DriverBE014134 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        For system sleep the 8042 driver leaves clock and interrupt on for the ports named as wake sources and switches the others off; devices keep their settings. On resume it holds both ports off, keeps the bytes sent while waking for delivery, and compares the controller's configuration with what it wrote: a difference means the controller was reset and everything is brought up again; otherwise each device is asked whether it kept its settings and only one that did not is reset. `PS2HIDDriver.resumed` releases all keys held before the sleep.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md 16.4 leaves wake-capable devices armed without saying how a legacy controller does it. The key that wakes the system must not be lost, and a key released during sleep must not stay held.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2341, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
