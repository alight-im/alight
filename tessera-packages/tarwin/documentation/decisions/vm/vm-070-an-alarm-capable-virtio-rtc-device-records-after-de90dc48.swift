import DocKit

/// DocKit conversion of `VM-070` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-070 — An alarm-capable virtio RTC device records, after its counted queue positions, the…", path: "tarwin/decisions/vm/vm-070-an-alarm-capable-virtio-rtc-device-records-after-de90dc48")
enum DecisionVM070AnAlarmCapableVirtioRtcDeviceDE90DC48 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An alarm-capable virtio RTC device records, after its counted queue positions, the number of composed clocks in one byte and then each alarm's time, enable bit and pending-expiration bit. Restore validates the whole record before touching queues or host time, pins exactly the negotiated queues, and recreates a host alarm generation only for an alarm-capable clock recorded enabled. A host answer of already-expired makes the restored expiration pending; an enabled record whose host refuses or answers disabled makes the whole restore fail and resets the device. A pending expiration already in the record is preserved even when the recreated host generation is still armed, because the guest-visible notification is the state being migrated. Alarm-free devices keep the prior one-queue record unchanged.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.4 requires complete machine state while the virtio RTC specification leaves alarm timer ownership outside the device. The host generation is not independent state to serialize: it exists only to implement the guest-visible alarm facts. Recreating it from those facts avoids two copies that can diverge across a snapshot, while preserving the older alarm-free record keeps existing snapshots restorable.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2709, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
