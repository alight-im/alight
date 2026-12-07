import DocKit

/// DocKit conversion of `PN-071` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-071 — readPanicEvidence and validatePanicEvidence additionally decode the terminal log-tail…", path: "tarwin/decisions/pn/pn-071-readpanicevidence-and-validatepanicevidence-additionally-043a050b")
enum DecisionPN071ReadpanicevidenceAndValidatepanicevidenceAdditionally043A050B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `readPanicEvidence` and `validatePanicEvidence` additionally decode the terminal log-tail record's 56-byte payload as a canonical `PanicCause` and require its panic code to map to the same §35 diagnostic as the record's fixed cause section. A mismatch invalidates the evidence before any consumer callback.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        OB-118 can prove only the terminal record's shape in `tarwin-trace`; without this bridge check, a structurally valid terminal cause record could contradict the fixed cause TLV and still be exported as fact. Validating the cross-field invariant beside the panic encoding keeps contradictory records from being archived as boot-failure evidence. `BootDiagnosticSource` performs the same payload check at its export boundary while retaining PN-070's narrower package graph: it already bridges `TarwinPanic` and `TarwinTrace`, decodes the terminal payload with the panic package's canonical decoder and compares the code through its §35 spelling.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 159, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
