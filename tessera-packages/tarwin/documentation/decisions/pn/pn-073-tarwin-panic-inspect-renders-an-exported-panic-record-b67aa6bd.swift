import DocKit

/// DocKit conversion of `PN-073` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-073 — tarwin-panic-inspect renders an exported panic record only after readPanicEvidence has validated it whole.", path: "tarwin/decisions/pn/pn-073-tarwin-panic-inspect-renders-an-exported-panic-record-b67aa6bd")
enum DecisionPN073TarwinPanicInspectRendersAnExportedB67AA6BD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarwin-panic-inspect` renders an exported panic record only after `readPanicEvidence` has validated it whole. The host renderer emits one canonical line-oriented report in reader order: fixed cause and length, one CPU per CPU with exact hexadecimal register bytes and backtrace PCs, then every complete kernel-log entry and non-placeholder trace item with exact hexadecimal payloads or raw subject/value words. Invalid evidence produces no partial diagnosis.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §28.4 makes the panic record boot-failure evidence, but exporting exact bytes alone leaves a host operator to reimplement the format before understanding why a machine failed. A renderer over the canonical streaming reader gives recovery archives a faithful human-readable diagnosis without adding a second panic-format decoder. Hexadecimal payload and register rendering is evidence-preserving across architectures rather than a guessed user-string or register ABI interpretation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 61, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
