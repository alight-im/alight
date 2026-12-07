import DocKit

/// DocKit conversion of `EX-041` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-041 — TcpFastOpen uses RFC 7413 option kind 34.", path: "tarwin/decisions/ex/ex-041-tcpfastopen-uses-rfc-7413-option-kind-34-valid-604a189d")
enum DecisionEX041TcpfastopenUsesRfc7413OptionKind604A189D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TcpFastOpen uses RFC 7413 option kind 34. Valid wire lengths are the even values 2 through 18: length 2 is an empty-cookie request, and a nonempty cookie is 4 through 16 bytes. Invalid lengths and non-SYN occurrences are ignored without rejecting the segment. The private server cookie format is 16 bytes: an eight-byte monotonic expiry followed by eight bytes of HMAC-SHA256 over a dedicated domain, the exact client IP bytes and expiry. Issue uses the current composition key; validation accepts the current or immediately previous rotation key in constant time, and expiry is strict.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §15.2/§15.3 names TcpFastOpen and fixes only the u32 endpoint-option shape. RFC 7413 supplies the option wire format and requires an expiring, IP-authenticating, rotating server cookie while deliberately leaving its private format to the implementation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 725, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
