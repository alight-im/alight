import DocKit

/// DocKit conversion of `PR-021` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-021 — Every outcome bit currently defined by tarwin-security is inside the probe manifest's…", path: "tarwin/decisions/pr/pr-021-every-outcome-bit-currently-defined-by-tarwin-security-b5504b21")
enum DecisionPR021EveryOutcomeBitCurrentlyDefinedByB5504B21 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Every outcome bit currently defined by tarwin-security is inside the probe manifest's known-outcome mask, but architecture admissibility is selective: x64 requires UMIP's user-mode instruction prevention outcome and may use PKS/LASS overlay bits; AArch64 may use FPAC, GCS, S1POE and EPAN bits but never UMIP; rv64 rejects all of those architecture-specific optional bits because Zicfiss is already the backward-edge outcome. A supplemental hardware-shadow-stack outcome is valid only on AArch64, since x64 CET and rv64 Zicfiss are mandatory mechanisms represented by backward-edge integrity rather than a second probe bit.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.4 requires exact equality with the running kernel's hardening, while tarwin-security owns the outcome vocabulary. When that vocabulary grew, a probe-local partial mask both rejected mandatory x64 outcomes and lacked architecture rules for the new optional outcomes. Mirroring the complete vocabulary centrally and making only architecture admissibility probe-specific keeps the signed word exact without weakening optional hardware into a probe-selected downgrade.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 352, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
