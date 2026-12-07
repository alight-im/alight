import DocKit

/// DocKit conversion of `PN-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-001 — TarwinPanic does not define the panic record's bytes.", path: "tarwin/decisions/pn/pn-001-tarwinpanic-does-not-define-the-panic-record-s-1d5dc81e")
enum DecisionPN001TarwinpanicDoesNotDefineThePanic1D5DC81E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TarwinPanic` does not define the panic record's bytes. It owns the §30 sequence, the cause, the per-CPU capture area, the lockup detectors, watchdog servicing, critical-service supervision and the recovery session; the record of §28.4 is written through `PanicPlatform.writeRecord`, whose composition feeds the capture area to the observability package's record writer. The package depends only on `kcore`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §28.4 owns the record format and one format must have one definition. Keeping §30 behind protocol boundaries makes integration a linking exercise, as the train requires.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2765, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
