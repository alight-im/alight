import DocKit

/// DocKit conversion of `VM-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-007 — tvmm represents firmware hot-plug notification as a bounded power-of-two ring of typed…", path: "tarwin/decisions/vm/vm-007-tvmm-represents-firmware-hot-plug-notification-as-a-1c4021cd")
enum DecisionVM007TvmmRepresentsFirmwareHotPlugNotification1C4021CD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        tvmm represents firmware hot-plug notification as a bounded power-of-two ring of typed CPU/PCI events with monotonic sequence numbers. The firmware transport consumes an event only after accepting it; a full ring refuses publication before the hot-plug state transition that depends on it, applying backpressure rather than losing topology changes. PCI insertion publishes before the slot becomes visible; PCI withdrawal publishes once before hiding, and cleanup retries never duplicate it. The copied frontier is an absolute count and cannot move backwards. The machine device loop serializes the ring with CPU and PCI state transitions.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.4 requires device and CPU hot-plug but not a firmware notification representation. Firmware-visible events must not be dropped because a guest that misses one permanent topology transition cannot recover it by polling current state alone. A bounded ring is required for resource limits; therefore backpressure into the serialized hot-plug operation is the only lossless failure mode.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1205, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
