import DocKit

/// DocKit conversion of `EX-062` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "EX-062 — DSS mappings and their checksum pseudo-headers use subflow sequence numbers relative to…", path: "tarwin/decisions/ex/ex-062-dss-mappings-and-their-checksum-pseudo-headers-use-41da01b1")
enum DecisionEX062DssMappingsAndTheirChecksumPseudo41DA01B1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocText(#"""
        DSS mappings and their checksum pseudo-headers use subflow sequence numbers relative to that subflow's SYN, including on joined subflows. TCP retransmission tables continue to use absolute TCP sequence numbers, with wrapping conversion at the wire boundary.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references")

        DocText(#"""
        RFC 8684 §3.3.1 defines the SYN as relative sequence zero so middleboxes may rewrite a subflow ISN without changing MPTCP mappings or checksums.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 754, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row is the canonical source until the DocKit pipeline renders the converted tree end-to-end.
        """#)
    }
}
