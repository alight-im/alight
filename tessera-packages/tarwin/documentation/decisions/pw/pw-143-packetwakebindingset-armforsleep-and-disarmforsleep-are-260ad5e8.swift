import DocKit

/// DocKit conversion of `PW-143` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-143 — PacketWakeBindingSet.armForSleep and disarmForSleep are the registry-cycle dispatcher…", path: "tarwin/decisions/pw/pw-143-packetwakebindingset-armforsleep-and-disarmforsleep-are-260ad5e8")
enum DecisionPW143PacketwakebindingsetArmforsleepAndDisarmforsleepAre260AD5E8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `PacketWakeBindingSet.armForSleep` and `disarmForSleep` are the registry-cycle dispatcher for kernel-matched packet wake. They call `WakeSourceRegistry.armForSleep` and `disarmForSleep` once, route sources the table handles through each device's binding, and route interrupts, wake timers, hardware-matching network devices and unbound network patterns to the board operations the composition supplies. Rollback uses the same routing as arming. The retained packet-match closure is still supplied by the composition and must answer `WakeSourceRegistry.matchPacket` for the device the table supplies under the composition's registry lock.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        PW-142 made device lookup fixed and exact but still made every composition duplicate the dispatch in its registry callbacks. That duplication is where a hardware-matching device, an unknown network pattern or a rollback can be routed inconsistently between arming and resume. One dispatcher keeps the registry's reverse-order rollback and recovery semantics while preserving the boundary that the binding table cannot know interrupt, timer or hardware network operations. The match closure remains composition-owned because the registry lock belongs to the kernel's wake-source space, not to this package. Tests: `TarwinPowerNetWakeTests.BindingSet` registry-dispatch cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 158, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
