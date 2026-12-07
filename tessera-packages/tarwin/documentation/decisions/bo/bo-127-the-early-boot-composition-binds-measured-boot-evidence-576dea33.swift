import DocKit

/// DocKit conversion of `BO-127` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-127 — The early-boot composition binds measured-boot evidence to the live machine rather than…", path: "tarwin/decisions/bo/bo-127-the-early-boot-composition-binds-measured-boot-evidence-576dea33")
enum DecisionBO127TheEarlyBootCompositionBindsMeasured576DEA33 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The early-boot composition binds measured-boot evidence to the live machine rather than to the handed log alone. `verifyMeasuredBootLog` walks the pinned log exactly once: it must be a well-formed crypto-agile log walking exactly to its end, recording exactly one boot-set measurement of the handed boot-set bytes on PCR 8 followed by exactly one boot-configuration measurement on PCR 9, with the developer-mode statement absent or exactly once directly behind the configuration carrying the fixed statement's digest; a log that cannot walk, that misses or misorders those measurements, that measures different bytes or that carries the statement in any other position or form is exact named structural evidence of the bytes themselves. PCRs 8 and 9 are then replayed from their zero initial values over the complete log and each must equal the caller's live read of the same register; an unreadable or disagreeing register is exact machine evidence named by index. `EarlyBootComposition.admitMeasuredBoot` requires the admitted handoff, refuses admission when the immutable block carries no log extent, requires the pinned log and boot-set bytes to exactly cover the extents the immutable block published, and admits one-shot; the admitted artifact carries the developer-mode evidence and the exact PCR 8 and 9 values proven equal to the live registers.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.4 requires measured-boot evidence but a log carries no proof of the machine it was measured on: replay alone authenticates nothing because a substituted log replays to substituted values, so equality with the live registers is the binding. Requiring the pinned bytes to exactly cover the handoff's published extents keeps a mismatch corruption or caller substitution rather than a second opinion about where the evidence lives. Admission changes no machine state beyond the reads and is therefore not an IM-044 phase. Tests: `MeasuredBootVerificationTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 145, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
