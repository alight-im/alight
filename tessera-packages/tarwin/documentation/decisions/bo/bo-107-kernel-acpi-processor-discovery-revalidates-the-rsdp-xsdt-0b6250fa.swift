import DocKit

/// DocKit conversion of `BO-107` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-107 — Kernel ACPI processor discovery revalidates the RSDP, XSDT and exactly one MADT inside…", path: "tarwin/decisions/bo/bo-107-kernel-acpi-processor-discovery-revalidates-the-rsdp-xsdt-0b6250fa")
enum DecisionBO107KernelAcpiProcessorDiscoveryRevalidatesThe0B6250FA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel ACPI processor discovery revalidates the RSDP, XSDT and exactly one MADT inside the caller's physical-address-indexed pinned window before using firmware's CPU inventory (`admitACPIProcessors`). Both RSDP checksum forms, the XSDT checksum and the MADT checksum cover exactly their declared bytes; an entry outside the pinned window is a discovery refusal because it cannot be proven not to name a second MADT. Non-MADT child tables are not interpreted by this proof. The MADT inventory parser has a checked form (`admitMADTProcessors`) whose exact evidence distinguishes table truncation, checksum failure, malformed processor records, wrong-family records, duplicate hardware or ACPI identities, empty inventory and scratch capacity; the optional `madtProcessors` compatibility form only collapses that evidence for callers already on the terminal bad-boot path.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.1 requires the machine's firmware processor inventory and section 6.6 makes corrupt boot evidence terminal, but neither says how ACPI tables are admitted before that inventory is trusted. Revalidating the complete root chain inside the pinned window keeps table pointers from becoming authority outside memory the caller proved, requiring exactly one checksum-valid MADT makes the supported population exact rather than silently empty or ambiguous, and checked parser evidence keeps malformed firmware distinguishable instead of collapsing every refusal into bad boot. Tests: `ACPIProcessorDiscoveryTests` and `ProcessorTableTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3115, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
