import DocKit

/// DocKit conversion of `OB-035` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-035 — A run-time diagnostic is a TarwinDiagnosticReport: the section 35 code, one subject…", path: "tarwin/decisions/ob/ob-035-a-run-time-diagnostic-is-a-tarwindiagnosticreport-the-dce51b97")
enum DecisionOB035ARunTimeDiagnosticIsADCE51B97 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A run-time diagnostic is a `TarwinDiagnosticReport`: the section 35 code, one subject word (the process, device, slot or other identifier the reporting package knows) and one detail word. Its log payload is the twelve-byte code, a space, the subject as sixteen lowercase hexadecimal digits, a space and the detail likewise; only that exact form parses back. It is logged through the kernel log ring under the diagnostic's own category, at a level set by the mandated response: fault for a panic; error for process termination, jetsam, boot-set rejection, boot refusal, device-grant refusal and driver restart; warning for a refused operation and slot fallback; notice for an unavailable feature. The three build-error codes have no level and cannot be reported at run time. A log entry is read back as a report only when its category and level are the diagnostic's own.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 35 defines the codes but not how a running kernel reports one. A fixed text payload reads as the code in any log viewer, is recoverable exactly by the logger and crash services, and needs no allocation on a panic path. Tying the entry to the diagnostic's category and level keeps another component's log text from passing as a kernel diagnostic.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 425, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
