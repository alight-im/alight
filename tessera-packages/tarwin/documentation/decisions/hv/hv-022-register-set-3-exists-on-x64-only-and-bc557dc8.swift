import DocKit

/// DocKit conversion of `HV-022` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-022 — Register set 3 exists on x64 only and is the system state: 24 words holding CR0, CR3…", path: "tarwin/decisions/hv/hv-022-register-set-3-exists-on-x64-only-and-bc557dc8")
enum DecisionHV022RegisterSet3ExistsOnX64BC557DC8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Register set 3 exists on x64 only and is the system state: 24 words holding CR0, CR3, CR4, EFER, the GDTR and IDTR base and limit, and CS, DS, ES, FS, GS, SS, TR and LDTR as a descriptor word (selector, attributes in VMCB form, limit) and a base. `setRegisters` refuses, at the call, every combination the processor would refuse at entry (reserved bits, paging without protection, long mode without PAE, LMA not matching LME and paging, non-canonical bases, an unusable CS or TR, a privilege mismatch between CS and SS) and every bit the kernel owns (EFER.SVME, CR4.VMXE, CR4.SMXE, CR4 bits for features the machine was not created with). Other architectures answer feature-unavailable.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23.3 does not list register sets. An x64 vCPU cannot leave reset, enter long mode for a direct boot or be snapshotted without this state, whereas arm64 and rv64 guests are entered through the program state alone. Validating at the call keeps `run` from failing on VMM-supplied state and keeps unchecked values out of the VMCB and VMCS
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1572, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
