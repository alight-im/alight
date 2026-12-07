import DocKit

/// DocKit conversion of `NET-097` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-097 — A TCP connection tuple is an inline TcpTuple of two NetAddress values and ports…", path: "tarwin/decisions/net/net-097-a-tcp-connection-tuple-is-an-inline-tcptuple-136afe87")
enum DecisionNET097ATcpConnectionTupleIsAn136AFE87 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A TCP connection tuple is an inline `TcpTuple` of two `NetAddress` values and ports (`tarwin-net/Sources/TarwinNet/ConnectionTable.swift`, compiled by `check-kernel-profile.sh`); conversion to the `TcpFlow` used by the demultiplexing index happens in place and refuses mixed families. `ConnectionTable` itself remains the hosted owner of connection slots and `FlowTable` words in `LegacyArrayForms.swift` until `TcpConnection` is converted.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.1 puts TCP demultiplexing on the kernel fast path, while the kernel profile (AC-008, NET-036) allows no array. The tuple previously copied both addresses into Swift arrays even though the table immediately converted them back to inline flow keys. Keeping one inline identity removes that allocation without changing tuple ownership, reversal or path-versus-identity semantics; `ConnectionTableTests` covers lookup, reversal, generation reuse and the MTU identity rule.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1997, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
