import DocKit

/// DocKit conversion of `FZ-040` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-040 — The system-exit target treats AArch64 ESR syndromes and RISC-V virtual-instruction trap…", path: "tarwin/decisions/fz/fz-040-the-system-exit-target-treats-aarch64-esr-syndromes-e694bed6")
enum DecisionFZ040TheSystemExitTargetTreatsAarch64E694BED6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `system-exit` target treats AArch64 ESR syndromes and RISC-V virtual-instruction trap state as raw architectural input. Inputs choose the syndrome or cause, status, program counter, transformed instruction, interrupt-pending state, delegation policy and instruction-fetch faults. An independent oracle decodes HVC immediates with every RES0 bit validated, WFI only in its exact zero-ISS form and only with no interrupt pending, MSR/MRS selectors in op0/op1/CRn/CRm/op2 order with XZR source behavior, and RISC-V WFI/read-only-CSR forms from either the transformed instruction or exactly two ordered halfword fetches. The oracle also predicts the precise delegation, register-read and fetch callback sequences, so malformed input cannot become authority by reaching a policy or register bank through a side door.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23.3 makes system-register and CSR exits part of the fixed hypervisor contract and section 34.1 requires negative architectural coverage. Nested virtualization and corrupted trap state can produce bit combinations real hardware does not; fail-closed decoding must therefore be exact rather than a mask-and-decode approximation. Callback-sequence comparison is necessary because the exit record alone cannot show whether authority was consulted before validation or a register was read for a direction that has no source operand. Tests `SystemExitFuzzTests`; target `tarwin-fuzz --target system-exit`. The first landing exposes the open `arm-malformed-esr-accepted` finding recorded in the fuzz README; it remains a defect of `tarwin-hv`, not a waiver.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2888, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
