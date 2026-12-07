import DocKit

/// DocKit conversion of `BO-126` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-126 — rv64 processor publication over the SBI HSM hart_start transport is bound to mechanism…", path: "tarwin/decisions/bo/bo-126-rv64-processor-publication-over-the-sbi-hsm-hart-9aaf5037")
enum DecisionBO126Rv64ProcessorPublicationOverTheSbi9AAF5037 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 processor publication over the SBI HSM `hart_start` transport is bound to mechanism evidence probed from the machine before any publication write or machine-visible doorbell. `RV64SBIHSMProbe.probeHSM` issues exactly one base-extension `sbi_probe_extension` ECALL with the HSM identifier in a0, the probe function identifier in a6 and the base extension identifier in a7. A nonzero probe error is exact refusal evidence, a successful zero value is exact HSM-absent evidence, and any nonzero presence value admits the mechanism. The read-only probe consumes nothing on refusal or absence, while a present answer is admitted one-shot; publication or startup over `.sbiHartStart` without that evidence fails before any machine-visible transition.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        SBI carries no firmware table or memory artifact to bind, so the probe answer is the entire mechanism evidence and must be read at the point of admission. Unlike the hart-start doorbell, probing changes no machine state, so retry after absence or refusal is legitimate; re-admitting a present answer is not, because the first answer is the artifact. This is the BO-125 doorbell's missing presence half. Tests: `RV64SBIHSMProbeTests` and `EarlyBootCompositionTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 156, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
