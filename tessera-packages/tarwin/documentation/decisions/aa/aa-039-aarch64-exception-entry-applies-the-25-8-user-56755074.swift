import DocKit

/// DocKit conversion of `AA-039` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-039 — aarch64 exception entry applies the §25.8 user-to-kernel branch-history mitigation in…", path: "tarwin/decisions/aa/aa-039-aarch64-exception-entry-applies-the-25-8-user-56755074")
enum DecisionAA039Aarch64ExceptionEntryAppliesThe2556755074 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        aarch64 exception entry applies the §25.8 user-to-kernel branch-history mitigation in the shared vector path, for lower-EL slots only, before the entry's first indirect branch, call or return. The form is one per-CPU control word at offset 32 of the TPIDR_EL1 control block (`ArmEntrySpeculationControl`): none, the FEAT_CLRBHB instruction plus ISB, a loop of taken branches with a 16-bit count, or `SMCCC_ARCH_WORKAROUND_3` over SMC. Every form and the same-EL bypass join at one SB; a word that names no form, or a loop of zero iterations, stops the CPU. `armSpeculationAdmission` resolves the word per CPU from that CPU's own registers in this order: CSV3 = 0 or CSV2 = 0 is unsupported; CSV2_3 or ECBHB needs nothing; CLRBHB uses the instruction; a row of `ArmSpeculationModelTable` (implementer and part, all revisions) gives the loop count; firmware's `SMCCC_ARCH_FEATURES` answer decides last; anything else is unsupported. The table's loop counts are those of Linux `arch/arm64/kernel/proton-pack.c` (k = 8, 11, 24, 32, 38, 132), read from mainline on 2026-12-02. `initializeControlWords` takes the word as a required argument.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.4 requires entry to apply the CPU's mitigation and section 25.8 requires a per-model table with no weaker fallback (SE-003). The word is per CPU because big.LITTLE cores need different sequences. The table is consulted before firmware so a listed core pays a short loop instead of an EL3 round trip on every system call. SMC is the conduit because Tarwin is the EL2 host and HVC would trap to itself. The single SB join keeps a mispredicted form-selection branch from skipping the mitigation speculatively. `tarwin-security` owns which mitigation classes a model needs; only the architecture package can hold the instruction sequence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1506, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
