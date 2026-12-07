import DocKit

/// DocKit conversion of `AX-041` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-041 — The x64 user-to-kernel mitigations are one per-CPU word at GS:48…", path: "tarwin/decisions/ax/ax-041-the-x64-user-to-kernel-mitigations-are-one-65df6a70")
enum DecisionAX041TheX64UserToKernelMitigations65DF6A70 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 user-to-kernel mitigations are one per-CPU word at GS:48 (`X64EntrySpeculationControl`) that `x64SpeculationAdmission` resolves per CPU from CPUID, IA32_ARCH_CAPABILITIES and `X64SpeculationModelTable` (versioned with the train), and that the common entry acts on only for entries from user mode (exceptions, interrupts and SYSCALL), after the whole frame is saved and before the first return or indirect branch executed for the entry. Bit 0 selects the short and bit 4 the long software branch-history-clearing sequence, bit 1 return stack filling (32 entries, also unwinding the supervisor shadow stack when CET is active), bit 2 a predictor barrier whose IA32_PRED_CMD value is bits 31:24 (IBPB, or SBPB where enumerated), bit 3 IBRS switched at the boundary with the kernel's IA32_SPEC_CTRL value in bits 47:32 and the user's in bits 63:48, written back on both return paths. Intel: a CPU without RDCL_NO or without IBRS is refused; BHI_NO needs nothing at entry, BHI_CTRL sets BHI_DIS_S once, otherwise the table's sequence for the model and the long sequence for a model the table does not list; RRSBA_DIS_S is set where enumerated; IBRS_ALL sets IBRS once, otherwise IBRS is switched at the boundary with return stack filling. AMD: a family the table does not list is refused; Automatic IBRS (EFER bit 21), else always-on IBRS set once, else IBRS switched with return stack filling, else refused; families 17h and 19h without SRSO_NO or SRSO_USER_KERNEL_NO take SBPB at entry, or IBPB where it clears return predictions (IBPB_BRTYPE, or before family 19h), else are refused. The process-switch barrier (AX-026) is followed by return stack filling.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 18.4 and 25.8 require the CPU's mitigations at exception entry and a table of models, without naming the x64 mechanisms or where in the entry they run. The word keeps the entry path free of CPUID and table lookups, as on aarch64 (AA-039); refusing a CPU that cannot be mitigated follows section 1.4 rule 5; choosing the long sequence for unlisted Intel models is safe on every core the short one covers. Under QEMU's TCG, which does not keep IA32_SPEC_CTRL, `tests/SpeculationEntryProbe` runs only the forms that write no MSR.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1729, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
