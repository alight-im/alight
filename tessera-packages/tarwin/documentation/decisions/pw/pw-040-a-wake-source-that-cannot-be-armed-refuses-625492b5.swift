import DocKit

/// DocKit conversion of `PW-040` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-040 — A wake source that cannot be armed refuses the sleep. power.wake registers a network…", path: "tarwin/decisions/pw/pw-040-a-wake-source-that-cannot-be-armed-refuses-625492b5")
enum DecisionPW040AWakeSourceThatCannotBe625492B5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A wake source that cannot be armed refuses the sleep. `power.wake` registers a network pattern for a device that cannot hold one while the machine sleeps (the QEMU machines have no network device): the pattern is matched against packets through the registry, and arming it fails, which ends the sleep as `armingFailed` with every source armed before it disarmed again and nothing suspended. The case records `network-wake-devices 0` and claims no wake by packet.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §26.2 lists matching network packets as a wake source and does not say what a sleep does when a device cannot arm one. Sleeping without a registered source would lose the wake its owner was promised; refusing is the fail-closed reading and is what `WakeSourceRegistry.armForSleep` already does. Stating the count keeps the case from being read as evidence of a packet wake.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1824, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
