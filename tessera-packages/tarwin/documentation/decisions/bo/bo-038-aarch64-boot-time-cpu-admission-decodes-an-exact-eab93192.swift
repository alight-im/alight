import DocKit

/// DocKit conversion of `BO-038` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-038 — AArch64 boot-time CPU admission decodes an exact little-endian snapshot in tarboot…", path: "tarwin/decisions/bo/bo-038-aarch64-boot-time-cpu-admission-decodes-an-exact-eab93192")
enum DecisionBO038Aarch64BootTimeCpuAdmissionDecodesEAB93192 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        AArch64 boot-time CPU admission decodes an exact little-endian snapshot in tarboot itself, without heap allocation or a dependency on the kernel's runtime architecture package: words 0–11 are CurrentEL, ID_AA64PFR0/1, ID_AA64ISAR0/1/2, ID_AA64MMFR0/1/2, CNTFRQ, MIDR and MPIDR; optional words 12–16 are PFR2, ZFR0, SMFR0, MMFR3 and MMFR4, with absent extension words read as their zero reset meaning. Optional feature bits use the same first twelve positions as that package: MTE2, MTE3, GCS, FPAC, EPAN, GICv4.1, stage-1 LPA2, stage-2 LPA2, NV2, RME, SVE2 and SME2. Runtime translation helpers remain outside the ordinary boot payload; only diagnostics that explicitly exercise them link the architecture modules.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.1 admission is part of the boot proof, while BO-025 requires tarboot's pre-kernel half to be no-allocation and independently linkable. Keeping the small register decoder in the boot boundary lets the loader admit hardware before kernel runtime code exists; reusing the architecture package's bit order keeps later SMP/feature integration a linking exercise rather than a second feature taxonomy.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 289, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
