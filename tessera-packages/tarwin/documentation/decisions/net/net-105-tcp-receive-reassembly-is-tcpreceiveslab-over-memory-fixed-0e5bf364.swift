import DocKit

/// DocKit conversion of `NET-105` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-105 — TCP receive reassembly is TcpReceiveSlab over memory fixed at creation: the SYN-SENT…", path: "tarwin/decisions/net/net-105-tcp-receive-reassembly-is-tcpreceiveslab-over-memory-fixed-0e5bf364")
enum DecisionNET105TcpReceiveReassemblyIsTcpreceiveslabOver0E5BF364 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TCP receive reassembly is `TcpReceiveSlab` over memory fixed at creation: the SYN-SENT placeholder window reforms in the same memory when the handshake answer fixes scaling and base, the hosted array-owning `TcpReceiveWindow` remains only as a test bridge, and once the output and flight sides join the slab the whole memory is owner-supplied.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        NET-104's kernel-profile conversion requires connection storage in owner-supplied fixed words but does not state how a receive window whose scaling and base are fixed only by the handshake answer avoids reallocation. Reforming the placeholder in the same memory keeps the slab fixed from creation rather than replacing it mid-connection, and confining the array form to tests preserves hosted evidence without two production forms. Tests: the `TcpReceive` and `TcpReassembly` suites.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3109, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
