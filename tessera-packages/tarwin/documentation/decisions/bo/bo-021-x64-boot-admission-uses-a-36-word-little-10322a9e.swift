import DocKit

/// DocKit conversion of `BO-021` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-021 — x64 boot admission uses a 36-word little-endian scalar snapshot: CPUID rows 0…", path: "tarwin/decisions/bo/bo-021-x64-boot-admission-uses-a-36-word-little-10322a9e")
enum DecisionBO021X64BootAdmissionUsesA3610322A9E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 boot admission uses a 36-word little-endian scalar snapshot: CPUID rows 0, 80000000, 1, 7:0, 80000001, 80000007, D:0 and 8000000A as four zero-extended registers each, followed at words 32–33 by the complete IA32_VMX_PINBASED_CTLS and IA32_VMX_PROCBASED_CTLS2 values when CPUID reports VMX (zero otherwise); words 34–35 remain zero. The VMX capability MSRs' high halves are the allowed-one control bits. SVM evidence requires the covering extended leaf and both NPT and AVIC. A short or unsupported snapshot is no evidence, never a partial pass.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §5.1 names the mandatory x64 outcomes but not a boot-time evidence encoding. CPUID cannot prove VMX's EPT, unrestricted-guest or posted-interrupt controls, while the VMX MSRs fault on hardware without VMX, so the snapshot must capture the additional leaf and branch precisely on the VMX CPUID bit. Treating absent bytes as zero and requiring the complete conjunction keeps firmware or VMM aliasing fail-closed without changing the normative hardware requirement.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 283, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
