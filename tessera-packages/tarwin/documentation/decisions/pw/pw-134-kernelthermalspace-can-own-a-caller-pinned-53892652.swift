import DocKit

/// DocKit conversion of `PW-134` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-134 — KernelThermalSpace can own a caller-pinned ThermalPressureBroadcaster beside the zone…", path: "tarwin/decisions/pw/pw-134-kernelthermalspace-can-own-a-caller-pinned-53892652")
enum DecisionPW134KernelthermalspaceCanOwnACallerPinned53892652 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelThermalSpace` can own a caller-pinned `ThermalPressureBroadcaster` beside the zone, poll and propagation tables. Every stored evaluation publishes its visible band to that broadcaster after machine enforcement, while the thermal lock is still held; publication only links subscribers into the pending ring. The broadcaster has its own leaf lock. Registration, unregistration, audit and bounded delivery take that lock without the thermal lock, and `drainThermalPressure` is the composition's delivery point where channel writes are allowed. Process teardown drops the owner's zones, poll entries and pressure subscriptions in the thermal-before-pressure lock order.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        PW-132 built the fixed System-channel fan-out, but no kernel boundary owned it: every composition would otherwise invent a second serialization between the state in force, enforcement, process teardown and subscriber delivery. Publishing after propagation keeps a subscriber from observing a pressure state before the machine has taken the frequency and class decisions of that same evaluation, while keeping channel writes out of the thermal spin lock. A separate leaf lock is the narrowest serialization that makes delivery safe without blocking evaluation behind a backpressured channel. Owner teardown shares the process authority of the zone registry because a dead process must neither continue to supply sensor input nor retain a live pressure subscription. Draining under the thermal lock was rejected because channel writes may contend with service state and PW-132 deliberately separates publication from delivery. An unserialized broadcaster handed directly to the composition was rejected because registration, publication, teardown and drain would race. Publishing before enforcement was rejected because subscribers could observe a state whose frequency or class decision was not yet installed.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 241, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
