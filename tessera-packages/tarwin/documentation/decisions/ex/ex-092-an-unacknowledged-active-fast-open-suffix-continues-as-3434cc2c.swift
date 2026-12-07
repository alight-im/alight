import DocKit

/// DocKit conversion of `EX-092` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-092 — An unacknowledged active Fast Open suffix continues as initial transmission after…", path: "tarwin/decisions/ex/ex-092-an-unacknowledged-active-fast-open-suffix-continues-as-3434cc2c")
enum DecisionEX092AnUnacknowledgedActiveFastOpenSuffix3434CC2C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An unacknowledged active Fast Open suffix continues as initial transmission after promotion, segmented contiguously within the post-handshake output limit rather than waiting for loss recovery. In multipath use the first continuation segment repeats the immutable MP_CAPABLE first-data mapping for the whole suffix, later fragments carry no fresh mapping, and a repeated identical mapping is tolerated while reassembly is pending. The receiver may span MP_CAPABLE first-data mappings exactly like DSS mappings; ACK-only DSS during a pending span remains reverse signaling, not a competing mapping.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 7413 section 5.1 requires data after SND.UNA to be included in the first ACK packet, and RFC 8684 section 3.3.1 makes one mapping independent of TCP segmentation and immutable once declared. Treating the continuation as one committed sequence range is the only reading that satisfies both: segmentation may change, but the mapping, checksum coverage and receive-plane atomicity may not.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 784, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
