import DocKit

/// DocKit conversion of `AA-074` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-074 — Stage-two TLB invalidation operands take the virtual machine's stage-two input address…", path: "tarwin/decisions/aa/aa-074-stage-two-tlb-invalidation-operands-take-the-virtual-431d62ed")
enum DecisionAA074StageTwoTlbInvalidationOperandsTake431D62ED {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Stage-two TLB invalidation operands take the virtual machine's stage-two input address width explicitly (`inputAddressBits`, architecturally 25 through 56 bits for the TxSZ and operand-field encoding). `armStage2TlbiOperand` refuses an IPA outside that width instead of hard-coding the 36-bit limit of today's `ArmStageTwo` model; the unlabelled spelling remains the compatibility form for that 36-bit composition. The executing stage-one primitives also carry the descriptor format through to operand validation, defaulting to the existing 48-bit format, so a 52-bit LPA2 high-half address is not rejected merely because the convenience entry point dropped the regime fact.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 18.3 and 23.1 make invalidation depend on the address regime and the VM's guest-physical address space, but neither fixes a Swift API. Encoding against the machine evidence prevents an out-of-range guest-physical page from being silently truncated into a low alias, while keeping source compatibility for the existing 36-bit machine model. Defaulting the stage-one format preserves current callers and makes the LPA2 regime explicit where a composition has it. `stage2TlbiOperands` covers the width boundaries, maximum encodable 56-bit page, misalignment, aliasing refusal and compatibility behavior.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2852, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
