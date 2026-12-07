import DocKit

/// DocKit conversion of `HV-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-005 — Virtual-machine creation configuration validates only architecture-independent shape in…", path: "tarwin/decisions/hv/hv-005-virtual-machine-creation-configuration-validates-only-dc3ddfa1")
enum DecisionHV005VirtualMachineCreationConfigurationValidatesOnlyDC3DDFA1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Virtual-machine creation configuration validates only architecture-independent shape in the type itself: nonzero guest address width no greater than 63 bits, and the interrupt-controller kind paired to its architecture (vGICv3/ITS on aarch64, local APIC on x64, AIA/IMSIC on rv64). CPU-feature bits remain architecture-specific opaque input to host-capability intersection; width limits and optional nested/confidential modes are rejected at admission against kernel-discovered host facts rather than hard-coded into configuration construction.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23.3 names the configuration fields but not their encoding or per-architecture maxima. Pair validation is a type invariant because a mismatched controller is meaningless; capability-dependent limits must remain host facts so one kernel can support different silicon without a VMM-supplied claim becoming authority.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1198, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
