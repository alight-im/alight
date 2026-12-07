import DocKit

/// DocKit conversion of `PW-142` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-142 — PacketWakeBindingSet is the fixed multi-device dispatch table behind a composition's…", path: "tarwin/decisions/pw/pw-142-packetwakebindingset-is-the-fixed-multi-device-dispatch-3ea6d79f")
enum DecisionPW142PacketwakebindingsetIsTheFixedMultiDevice3EA6D79F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `PacketWakeBindingSet` is the fixed multi-device dispatch table behind a composition's network-pattern wake operations. It owns no device memory itself: caller-pinned slots hold each kernel-matched device's worker, watch pointer and pinned `PacketWakeDeviceBinding`, while caller-pinned power-of-two buckets hold intrusive device hash chains. `handles` lets the registry callback route only kernel-matched network patterns to the table; `arm` and `disarm` forward to the device binding, with the table itself supplying the device to the match closure. Device insertion is composition-time fixed storage, removal is refused while the binding has anything armed, and lookup follows only the device's collision chain rather than unrelated interfaces or empty capacity.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        PW-140 made one device's tap sharing exact, but a machine with several kernel-matched interfaces still had no allocation-free way for the registry's per-registration callbacks to find the right worker, watch and binding. A composition scanning every interface would make each arming operation grow with machine size, while a growable dictionary would put allocation and rehashing in the sleep path. Keeping the table beside the bindings preserves fixed ownership and makes routing part of the package rather than folklore repeated by every composition. Tests: `TarwinPowerNetWakeTests.BindingSet`, including the 16/4,096-device lookup benchmarks.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 167, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
