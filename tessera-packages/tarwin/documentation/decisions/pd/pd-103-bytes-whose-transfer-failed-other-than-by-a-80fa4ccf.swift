import DocKit

/// DocKit conversion of `PD-103` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-103 — Bytes whose transfer failed other than by a cancel did not reach the printer: they are…", path: "tarwin/decisions/pd/pd-103-bytes-whose-transfer-failed-other-than-by-a-80fa4ccf")
enum DecisionPD103BytesWhoseTransferFailedOtherThan80FA4CCF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Bytes whose transfer failed other than by a cancel did not reach the printer: they are counted in `bytesDiscarded` and told to the client with a `lost(bytes:)` event, since an IPP exchange missing bytes cannot complete and the print service has to abort it. Transfers cancelled by suspend are sent again in order after resume.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2599, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
