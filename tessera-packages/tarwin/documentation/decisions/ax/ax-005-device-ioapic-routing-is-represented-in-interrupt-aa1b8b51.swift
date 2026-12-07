import DocKit

/// DocKit conversion of `AX-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-005 — Device IOAPIC routing is represented in interrupt-remappable format: the RTE carries…", path: "tarwin/decisions/ax/ax-005-device-ioapic-routing-is-represented-in-interrupt-aa1b8b51")
enum DecisionAX005DeviceIoapicRoutingIsRepresentedInAA1B8B51 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Device IOAPIC routing is represented in interrupt-remappable format: the RTE carries polarity, trigger, mask, an optional subhandle and the full 16-bit IRTE index in its architectural split fields, while vector, delivery mode and destination exist only in the referenced VT-d IRTE. Direct-format RTEs remain a compatibility serializer bounded to the legacy 8-bit destination field and are not the device-routing representation. Posted-interrupt IRTEs are outside the device port.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.1 makes interrupt remapping mandatory, so an implementation that programs direct IOAPIC vectors or destinations would silently bypass the IOMMU boundary. Encoding only the remappable device path keeps serialization aligned with the mandatory rule while preserving direct-format knowledge for firmware diagnostics and legacy handoff inspection.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1317, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
