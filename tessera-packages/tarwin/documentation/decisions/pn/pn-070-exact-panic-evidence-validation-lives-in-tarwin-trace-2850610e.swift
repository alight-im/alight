import DocKit

/// DocKit conversion of `PN-070` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-070 — Exact panic-evidence validation lives in tarwin-trace as validatePanicRecordEvidence…", path: "tarwin/decisions/pn/pn-070-exact-panic-evidence-validation-lives-in-tarwin-trace-2850610e")
enum DecisionPN070ExactPanicEvidenceValidationLivesIn2850610E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Exact panic-evidence validation lives in `tarwin-trace` as `validatePanicRecordEvidence`, beside the panic and tail formats. `collectPanic` and `BootDiagnosticSource` both require that proof before archiving or exporting the bytes; `TarwinPanicRecord`'s typed reader consumes the same proof but remains the bridge for callers that need CPU statuses as `TarwinPanic` types. Recovery no longer depends on the record package only to validate raw bytes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        PN-069 put the right proof at the recovery boundary but left the canonical validation in a bridge package, while the boot-time collector still accepted fixed-format bytes whose tails were malformed. Moving the validation to the format owner closes both paths with one implementation and removes a dependency edge without changing the byte-level acceptance rule PN-069 established.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 228, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
