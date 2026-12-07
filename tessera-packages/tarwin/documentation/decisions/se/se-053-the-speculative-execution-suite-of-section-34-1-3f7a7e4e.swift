import DocKit

/// DocKit conversion of `SE-053` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-053 — The speculative-execution suite of section 34.1 that this package carries is…", path: "tarwin/decisions/se/se-053-the-speculative-execution-suite-of-section-34-1-3f7a7e4e")
enum DecisionSE053TheSpeculativeExecutionSuiteOfSection3F7A7E4E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        The speculative-execution suite of section 34.1 that this package carries is `tarwin-security/tests/SpeculationExecutionProbe`: a bare-metal x64 guest under KVM with the host's CPU, linking the freestanding `TarwinSecurity`. It reads the processor's identity, requires a row for it in the train's mitigation table and the admission of SE-051 to refuse it without index masking, then makes a bounds-check-bypass attack (train the check, evict the bound, time a 256-page reload array) on a table read with and without the mask. The unmasked read is the control: when it recovers fewer than three quarters of a 16-byte secret the masked case reports `not-run`, never a pass, because a masked read that leaks nothing on a machine where nothing leaks proves nothing. The thresholds (three quarters, four measurements, a byte given up twice running to count against the mask) are the probe's, chosen so that a host shared with other work neither passes by silence nor fails by noise. The suite is per CPU model and one run covers one model, the host's. Only x64 is covered because the other two ISAs have no hardware here, and only the bounds-check class, because the other classes are mitigated in entry sequences and scheduling that belong to the architecture and scheduler packages.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2390, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
