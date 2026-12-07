import DocKit

/// DocKit conversion of `BO-039` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-039 — x64 boot-time CPU admission decodes BO-021's fixed mandatory snapshot in tarboot…", path: "tarwin/decisions/bo/bo-039-x64-boot-time-cpu-admission-decodes-bo-021-e86b7b55")
enum DecisionBO039X64BootTimeCpuAdmissionDecodesE86B7B55 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 boot-time CPU admission decodes BO-021's fixed mandatory snapshot in tarboot itself, without heap allocation or a dependency on the kernel's runtime architecture package. The decoder exposes the individual mandatory evidence for diagnostics and reports the x64.v3 closure including VAES, the SMEP/SMAP/UMIP conjunction, and either VMX with EPT, unrestricted guest and posted interrupts or SVM with NPT and AVIC. Its optional-feature result is zero: LA57, wider vector, AMX/APX, confidential-computing and other optional acceleration require separate architecture-owned evidence before use and are never inferred from this mandatory snapshot.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        BO-021 fixed the x64 evidence encoding but not where its admission logic lives. As on aarch64, tarboot must admit hardware before kernel runtime code exists while remaining independently linkable in the no-allocation boot profile. Making optional acceleration zero is conservative evidence, not a claim that the CPU lacks the feature: nothing may use an optional feature on the strength of a snapshot that does not establish its complete architectural contract.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 290, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
