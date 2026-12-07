import DocKit

/// DocKit conversion of `EX-044` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-044 — TcpFastOpen is endpoint option 20 with the §15.3 u32 boolean encoding.", path: "tarwin/decisions/ex/ex-044-tcpfastopen-is-endpoint-option-20-with-the-15-868354a2")
enum DecisionEX044TcpfastopenIsEndpointOption20With868354A2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TcpFastOpen is endpoint option 20 with the §15.3 u32 boolean encoding. It is pre-handshake state: unbound endpoints retain the last-set value for connect or listen, while live listeners, datagrams and streams reject mutation. Composition supplies server key rotation to the worker; an enabled listener constructs a cookie authority from that rotation, and absence of keys disables passive Fast Open even when the endpoint enables the option. Active connects request a cookie when none is cached and use a cached RFC-valid cookie otherwise. Connect completion harvests the SYN/ACK cookie into a bounded worker cache keyed by exact remote IP and port. Wire cookies remain opaque; the worker uses the private sixteen-byte expiry prefix only when it falls inside the configured lifetime window, and FIFO eviction bounds all other cache memory. The endpoint surface does not synthesize pre-connect SYN payload semantics; callers may still supply explicit SYN data only through the transport mechanism.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §15.2/§15.3 fixes the option name, number and u32 shape but not when handshake-only state may change or how cookies are keyed. Socket semantics make options precede connect/listen, and RFC 7413 leaves cookie cache ownership to the client implementation. Exact address+port keys preserve service separation; bounded opaque-cookie retention avoids unbounded memory without pretending to understand foreign cookie formats.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 733, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
