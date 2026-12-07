import DocKit

/// DocKit conversion of `DV-071` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-071 — USB enumeration evidence is validated as a fail-closed hierarchical decision core…", path: "tarwin/decisions/dv/dv-071-usb-enumeration-evidence-is-validated-as-a-fail-1bb0c179")
enum DecisionDV071UsbEnumerationEvidenceIsValidatedAs1BB0C179 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        USB enumeration evidence is validated as a fail-closed hierarchical decision core before any node is published: interface numbers are exactly the zero-based contiguous indices named by bNumInterfaces, each interface number has one alternate-zero setting, endpoint addresses are device-global across interfaces while alternates of the same interface may reuse them because only one is active, endpoint usage bits and SuperSpeed bulk packet size are exact, zero-packet isochronous evidence is admitted only as the zero-bandwidth alternate-zero form, and SuperSpeed endpoint companions are mandatory in sequence. Interrupt companions require zero attributes and a nonzero byte count no greater than max-packet times burst; isochronous companions apply their Mult capacity bound, while the SuperSpeedPlus secondary-companion bit is refused until that secondary evidence is modeled rather than half-consumed. Configuration power uses the USB 2 mA or USB 8 mA encoding and selection chooses the lowest-valued power-admissible configuration. `usb.speed` carries xHCI protocol speed IDs, whose numeric order is not bandwidth order, and port-path bytes are nonzero five-bit hub port numbers across at most the six downstream links of USB's seven-tier topology.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md §10.2 makes the xHCI driver own USB enumeration and configuration selection but does not spell out malformed-descriptor policy. Linux deliberately repairs some noncompliant devices; a kernel-facing match and authority boundary cannot silently reinterpret device identity or bandwidth evidence, so malformed evidence is refused rather than copied into published nodes. Interface-number contiguity and cross-interface endpoint uniqueness follow the configuration array and device-global endpoint-address model, while the lowest-valued admissible configuration is deterministic and matches USB practice without inventing class-specific policy.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1585, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
