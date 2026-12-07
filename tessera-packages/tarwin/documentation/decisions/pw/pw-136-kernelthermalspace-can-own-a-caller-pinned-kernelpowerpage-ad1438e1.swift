import DocKit

/// DocKit conversion of `PW-136` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-136 — KernelThermalSpace can own a caller-pinned KernelPowerPage beside its propagation table.", path: "tarwin/decisions/pw/pw-136-kernelthermalspace-can-own-a-caller-pinned-kernelpowerpage-ad1438e1")
enum DecisionPW136KernelthermalspaceCanOwnACallerPinnedAD1438E1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelThermalSpace` can own a caller-pinned `KernelPowerPage` beside its propagation table. After the propagation round has programmed every frequency ceiling and installed scheduler enforcement, and while the thermal lock is still held, the machine-facing composition answers `powerThermalCPUThrottle` from a call-scoped borrow of the propagation table; the space publishes the evaluation's fail-closed visible band and that machine-wide throttle through `KernelPowerPage.reviseThermal`, then publishes the same visible state to the pressure fan-out. The page hook is the same bounded `powerInfoPublished` signal as PW-135, invoked under the page's leaf lock inside the thermal lock. An out-of-range composition answer is clamped to 100 because the PowerInfo ABI cannot represent more and maximum throttling is the fail-closed end; a missing or stale service baseline makes the revision publish nothing without weakening enforcement, and the attempted revision is audit evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        PW-129 made the thermal policy revise an already published PowerInfo page, and PW-135 made the service publish the other half, but nothing connected the enforced machine answer to that writer. Revising after enforcement rather than before propagation gives processes a state that cannot precede the protection it describes; revising before pressure delivery means subscribers do not observe a fan-out state the process-visible page still lacks. The machine-wide throttle is necessarily composition policy because cluster count, heterogeneity and topology weights are outside the thermal core, yet the publication mechanism must remain serialized in the kernel space. Rejected alternatives: picking the maximum, mean or first cluster throttle inside `KernelThermalSpace`, because the space does not know machine topology or performance-cluster weighting; publishing before enforcement or after pressure delivery, because either order can make the process-visible state lag or precede protection already signaled elsewhere; and reconstructing the page from thermal state, because it would erase the service-owned facts PW-135 makes durable. Tests: `PowerThermalCallTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 221, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
