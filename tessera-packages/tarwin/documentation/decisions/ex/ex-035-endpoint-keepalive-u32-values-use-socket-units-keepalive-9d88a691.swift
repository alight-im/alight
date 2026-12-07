import DocKit

/// DocKit conversion of `EX-035` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-035 — Endpoint KeepAlive u32 values use socket units: KeepAlive is a boolean enable…", path: "tarwin/decisions/ex/ex-035-endpoint-keepalive-u32-values-use-socket-units-keepalive-9d88a691")
enum DecisionEX035EndpointKeepaliveU32ValuesUseSocket9D88A691 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Endpoint KeepAlive u32 values use socket units: KeepAlive is a boolean enable, KeepAliveIdle and KeepAliveInterval are seconds, and KeepAliveCount is a probe count. Disabling KeepAlive does not erase the numeric parameters; the composed defaults are 60 seconds idle, 10 seconds interval and 3 probes. TcpUserTimeout is milliseconds in the u32 wire value and nanoseconds inside the worker.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §15.3 fixes only the u32 shape, not units, defaults or whether disable clears parameters. Socket convention supplies the units; preserving parameters is the least destructive reading and lets enable/disable act as a boolean control.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 717, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
