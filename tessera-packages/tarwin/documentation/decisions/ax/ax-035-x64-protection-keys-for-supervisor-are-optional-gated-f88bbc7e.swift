import DocKit

/// DocKit conversion of `AX-035` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-035 — x64 Protection Keys for Supervisor are optional gated-writer acceleration, never…", path: "tarwin/decisions/ax/ax-035-x64-protection-keys-for-supervisor-are-optional-gated-f88bbc7e")
enum DecisionAX035X64ProtectionKeysForSupervisorAreF88BBC7E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 Protection Keys for Supervisor are optional gated-writer acceleration, never mandatory CPU admission or a substitute for read-only protected mappings. CPUID.7.0:ECX[31] is the only feature evidence; CR4.PKS is bit 24; IA32_PKRS is MSR 0x6e1 with access-disable/write-disable pairs in bits 31...0 and zero bits 63...32. Kernel leaf key bits are exactly bits 62...59, key zero remains ordinary memory and is never closed in IA32_PKRS, protected-data classes use nonzero keys, user leaves are outside the supervisor-key encoder, and a writer window clears both pair bits only for its nonzero target key while preserving and restoring every other pair exactly.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 5.1 and 25.2 require PKS to be used when present but do not choose its evidence boundary or representation in Tarwin's serializers. Keeping PKS outside mandatory admission follows the hardware table; exact leaf and MSR encodings prevent a nonzero user-key field from being mistaken for supervisor protection, while making the open value explicitly pair-local preserves the least-privilege state of every other protected-data class.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1646, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
