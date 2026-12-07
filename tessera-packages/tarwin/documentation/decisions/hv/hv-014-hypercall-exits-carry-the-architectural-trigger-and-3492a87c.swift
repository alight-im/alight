import DocKit

/// DocKit conversion of `HV-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-014 — Hypercall exits carry the architectural trigger and encoding facts only: HVC records…", path: "tarwin/decisions/hv/hv-014-hypercall-exits-carry-the-architectural-trigger-and-3492a87c")
enum DecisionHV014HypercallExitsCarryTheArchitecturalTrigger3492A87C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hypercall exits carry the architectural trigger and encoding facts only: HVC records its 16-bit immediate and whether the trap used the AArch32 encoding; VMX VMCALL, SVM VMMCALL and VS-mode SBI ECALL carry no immediate. Hypercall arguments and return ownership remain in the stopped vCPU's architectural register bank for the VMM to inspect or complete. AArch64 HVC syndrome bits 63...32 and 24...16 must be zero and IL must be set; x64 decoders consume normalized VMX basic-reason 18 or SVM exit-code 0x81 inputs rather than re-decoding overlapping raw encodings; a RISC-V interrupt cause can never satisfy the exact exception-cause equality.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23.3 requires hypercall exits for HVC, VMCALL/VMMCALL and SBI ECALL but does not define a cross-architecture hypercall ABI. Register conventions belong to the guest interface, so copying a selected register into a generic data field would invent authority and hide the rest of the architectural state. Exact trigger metadata is sufficient and bounded, while validating syndrome/encoding inputs prevents malformed traps from becoming device or service effects.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1262, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
