import DocKit

/// DocKit conversion of `BO-050` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-050 — tarboot raises the four section 35 boot diagnostics as typed values (BootDiagnostic)…", path: "tarwin/decisions/bo/bo-050-tarboot-raises-the-four-section-35-boot-diagnostics-5b12db01")
enum DecisionBO050TarbootRaisesTheFourSection355B12DB01 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        tarboot raises the four section 35 boot diagnostics as typed values (`BootDiagnostic`) with their mandated responses and prints each as exactly one firmware text-console line holding only its code (`TARWIN-Bnnnn`, CR LF). `TARWIN-B0001` is raised only when the detached archive signature is refused; a structurally invalid archive, a member digest mismatch and an inadmissible native image stay distinct uncoded refusals. `TARWIN-B0003` is raised when well-formed protected state names an unconfirmed active slot with zero tries and selection therefore leaves it, for the other slot or, when that is exhausted too, for recovery; a recovery key, a persistent recovery request, malformed state and uncertain persistence raise nothing. `TARWIN-B0004` is raised when section 5 admission yields no `PlatformAdmission`. A machine without a firmware text console takes the same action without output.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 35 fixes the codes and responses but not which refusal maps to which code, the fallback case with both slots exhausted, or the transport before the kernel log exists. Printing only the code keeps tarboot free of wording and of any interactive surface (section 6.2 forbids a shell), and keeping damaged-archive refusals out of `B0001` stops a storage fault from being reported as a signing fault.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1738, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
