import DocKit

/// DocKit conversion of `PW-140` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-140 — PacketWakeDeviceBinding is the per-device join between WakeSourceRegistry.armForSleep…", path: "tarwin/decisions/pw/pw-140-packetwakedevicebinding-is-the-per-device-join-between-9c8d8f09")
enum DecisionPW140PacketwakedevicebindingIsThePerDeviceJoin9C8D8F09 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `PacketWakeDeviceBinding` is the per-device join between `WakeSourceRegistry.armForSleep` and a kernel-matched network worker tap. The binding is noncopyable, so only the state pinned beside a device can account for its one tap, and it counts registrations rather than duplicating the registry's variable-sized identity set. The binding attaches the worker filter and opens the device watch only for the first armed network-pattern registration of a sleep, counts later registrations of the same device into the same attachment, and closes the watch and detaches the filter only when the last armed registration is disarmed. A registration of another device, a non-pattern source, a second sleep token or a refused attachment fails without mutating the binding; an untap failure leaves the final count and attachment intact so the registry recovery pass retries the same disarm.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        `armForSleep` and `disarmForSleep` call the platform once for every registration, but `NetWorker.beginPacketWake` and `PacketWakeWatch` are device-wide singletons. Without an exact counted join, a device with two wake patterns either fails arming on its second registration or, worse, rollback or resume can close the tap while another armed pattern still depends on it. The registry cannot count this itself because it does not know which platform operations are per registration and which are per device; the worker cannot count it because it sees only one tap token. Keeping the binding beside the device preserves fixed ownership and the registry's rollback and recovery contracts. Tests: `PacketWakeTap` net-wake cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 181, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
