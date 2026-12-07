import DocKit

/// DocKit conversion of `PN-069` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-069 — BootDiagnosticSource accepts a previous kernel's panic record only when…", path: "tarwin/decisions/pn/pn-069-bootdiagnosticsource-accepts-a-previous-kernel-s-panic-bcdae252")
enum DecisionPN069BootdiagnosticsourceAcceptsAPreviousKernelSBCDAE252 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `BootDiagnosticSource` accepts a previous kernel's panic record only when `validatePanicEvidence` — the validation-only form of `readPanicEvidence`'s canonical reader — validates it whole: the committed TLV structure, every CPU's status, registers and backtrace section, and every complete log and trace tail record. A record whose checksum-valid tails are malformed is reported absent; when accepted, the export remains exactly the committed bytes. The recovery package joins `TarwinPanicRecord` for this one reader rather than rewalking the format.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        PN-068 made the exact interpretation canonical, but recovery still gated the diagnostic artifact on `panicSize` alone. That weaker proof accepted a committed record whose tail bytes were never valid log entries or trace rows, so a host archive could present corruption as boot evidence. Using the reader at the source boundary preserves the artifact byte-for-byte while making absence mean the same thing everywhere; validation stays bounded linear passes over a record that is then streamed once.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 235, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
