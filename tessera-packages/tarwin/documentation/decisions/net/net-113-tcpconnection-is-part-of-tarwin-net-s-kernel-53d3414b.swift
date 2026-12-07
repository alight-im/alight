import DocKit

/// DocKit conversion of `NET-113` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-113 — TcpConnection is part of tarwin-net's kernel-profile compiled list.", path: "tarwin/decisions/net/net-113-tcpconnection-is-part-of-tarwin-net-s-kernel-53d3414b")
enum DecisionNET113TcpconnectionIsPartOfTarwinNet53D3414B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TcpConnection` is part of tarwin-net's kernel-profile compiled list. The current toolchain's `-no-allocations` diagnostics are exact capture-box reports with file and line, and they named real heap traffic the optimizer had merely been trusted to eliminate: nested functions capturing mutable state in `RssKey.hash` (the sliding-window step) and `TcpConnection.nextDeadline` (the deadline fold). Both operations are capture-free now — the sliding-window step is a method taking that state `inout`, and the deadline fold is a free function — so the profile does not allocate by construction rather than optimization luck. The shaped-list machinery is retired: every converted network file is both shape-checked and compiled allocation-free for aarch64, x64 and rv64.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        NET-112 removed assertion strings as a candidate, but the remaining `<unknown>:0` instantiation-liveness hypothesis did not prove the connection allocation-free. Treating optimizer elimination as part of the correctness argument would make heap ownership depend on compiler luck; direct capture-free construction is the exact portable rule the kernel profile requires. The pump and worker object graph, listener, MPTCP pipe, Ethernet link and endpoint mailboxes remain unconverted, so this is admission of the converted set rather than completion of the whole network module. Tests and gate: `tarwin-net/check-kernel-profile.sh`; behavior unchanged in hosted tests.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 168, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
