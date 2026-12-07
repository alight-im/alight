import DocKit

/// DocKit conversion of `OB-055` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-055 — Arm SPE (ArmPmu.useProfiling(page:)) is used when ID_AA64DFR0_EL1.PMSVer is nonzero and…", path: "tarwin/decisions/ob/ob-055-arm-spe-armpmu-useprofiling-page-is-used-when-08cd3b35")
enum DecisionOB055ArmSpeArmpmuUseprofilingPageIs08CD3B35 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Arm SPE (`ArmPmu.useProfiling(page:)`) is used when ID_AA64DFR0_EL1.PMSVer is nonzero and PMBIDR_EL1.P is clear, with one translation granule of per-CPU kernel memory given by the composition. It samples instruction sessions only: PMSIRR_EL1.INTERVAL is the period rounded down to a multiple of 256 and must reach the CPU's minimum (PMSIDR_EL1.Interval); no random jitter, no filter, no timestamp or context packets; E0SPE and E1SPE follow the selection's user and kernel. The buffer pointer is set one largest record (PMSIDR_EL1.MaxSize) below the limit, so the buffer interrupt comes at every sample on a CPU whose records have that size. Before the buffer is read profiling is disabled and `PSB CSYNC; DSB NSH` executed. The registers are assembled by encoding.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The extension's interval counts operations, the unit of an instruction session, and nothing else has a period it can keep. An interrupt per sample is what makes the interrupted context the sampled one's, so the frame chain in the record belongs to the sampled instruction's thread. Jitter would make the number of samples differ from the periods counted. Encodings spare the build an assembler feature flag.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 445, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
