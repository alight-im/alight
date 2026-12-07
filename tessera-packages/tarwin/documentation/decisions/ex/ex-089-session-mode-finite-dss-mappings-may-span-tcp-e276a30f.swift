import DocKit

/// DocKit conversion of `EX-089` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-089 — Session-mode finite DSS mappings may span TCP segments.", path: "tarwin/decisions/ex/ex-089-session-mode-finite-dss-mappings-may-span-tcp-e276a30f")
enum DecisionEX089SessionModeFiniteDssMappingsMayE276A30F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Session-mode finite DSS mappings may span TCP segments. The receiver treats the mapped 16-bit payload length as the wire boundary, validates the checksum only after the final byte becomes contiguous in the TCP receive window, and only then exposes one mapping event to the receive plane. Out-of-order fragments already retained by TCP complete when their hole fills. A checksum failure at completion enters the ordinary MP_FAIL fallback state; an overlapping finite mapping before completion is a wire violation, while the reserved infinite mapping may supersede the span.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 section 3.3.1 makes the mapping length independent of one TCP segment and protects the whole mapping with one checksum. Delivering a prefix before validation would expose bytes that the checksum later condemns. Reusing the receive window keeps one copy of already acknowledged bytes and preserves ordinary TCP reordering semantics.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 781, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
