import DocKit

/// DocKit conversion of `BO-031` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-031 — Measured-kernel preparation requires a PlatformAdmission proof token.", path: "tarwin/decisions/bo/bo-031-measured-kernel-preparation-requires-a-platformadmission-9ded15c9")
enum DecisionBO031MeasuredKernelPreparationRequiresAPlatformadmission9DED15C9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Measured-kernel preparation requires a `PlatformAdmission` proof token. The token is constructed only from normalized section 5 platform facts plus one mandatory-feature result for every firmware-enabled CPU; it carries the admitted CPU count and the intersection of optional feature bits. A zero-count, refused or platform-inadmissible inventory has no token and therefore no boot preparation path.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §5 makes the mandatory hardware and every-core feature intersection a precondition for support, while §6.2 makes tarboot the booting authority. Leaving admission as a Boolean caller expectation would let an authenticated boot set bypass the hardware gate in the same way BO-027 closed premeasurement allocation; making the result proof-carrying binds the hardware gate into the boot composition without giving tarboot authority to invent platform evidence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 304, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
