import DocKit

/// DocKit conversion of `PW-108` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-108 — A device the kernel matches for is matched on the network worker's receive path…", path: "tarwin/decisions/pw/pw-108-a-device-the-kernel-matches-for-is-matched-6292c85e")
enum DecisionPW108ADeviceTheKernelMatchesFor6292C85E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A device the kernel matches for is matched on the network worker's receive path: `NetWorker.beginPacketWake` (nested package `tarwin-power/net-wake`, product `TarwinPowerNetWake`) attaches the device's `PacketWakeWatch` to the worker's ingress packet-filter site and opens it, and `endPacketWake` closes it and detaches; the sleep path calls them on the network task as the arming and disarming of that device's patterns. The tap is attached for the length of a sleep only, so it sits behind the filters the interface already has: a packet one of them drops or redirects wakes nothing. A packet is matched as the interface unit the driver delivered to the stack (before reassembly and before a coalesced train is split), so a pattern's offset on such a device counts from that unit's first byte. The tap always passes the packet. When the worker has no room for the attachment or the watch is open for another sleep the call is refused with nothing changed, and the device's patterns are not armed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §26.2 makes a matching packet a wake source and PW-105 and PW-106 left the receive path unnamed. The worker's ingress filter site (§21.3) is the one place every arriving unit of an interface passes, so no second receive hook is needed. Attached only while asleep, a running interface keeps its unfiltered path and pays nothing, not even PW-106's one load. A packet the interface's own filters refuse would be delivered to nobody after the wake, so waking for it only spends battery, and lets a sender the firewall rejects keep the machine awake. The worker's unit is the only form the tap can read in place. tarwin-net is above tarwin-power (§36.1) and is not in the Embedded profile, so the join is a package of its own. Measured through the worker with 16 and 4,096 devices holding patterns: the same cost per packet.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1892, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
