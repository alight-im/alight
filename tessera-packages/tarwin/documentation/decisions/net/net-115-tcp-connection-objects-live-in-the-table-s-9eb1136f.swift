import DocKit

/// DocKit conversion of `NET-115` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-115 — TCP connection objects live in the table's owner memory: TcpConnectionObjectTable…", path: "tarwin/decisions/net/net-115-tcp-connection-objects-live-in-the-table-s-9eb1136f")
enum DecisionNET115TcpConnectionObjectsLiveInThe9EB1136F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TCP connection objects live in the table's owner memory: `TcpConnectionObjectTable` formats one aligned object slot per `FlowTable` slot in caller storage, initializes a moved-in connection in place, moves it back out on removal and destroys live occupants at table teardown. The hosted `ConnectionTable` allocates only that object storage and the flow-index words; the per-connection class box and slot indirection of the array forms are retired from the kernel-profile path.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        NET-114 made listener backlog and promotion memory owner-supplied, but the connection objects themselves still hid per-connection allocation inside the transport table, blocking the kernel profile and divorcing object lifetime from the fixed ownership the table already enforces. Formatting object slots in caller storage makes connection memory as fixed and measured as the flow index itself, with destruction at teardown exact rather than collector-dependent. Tests: `ConnectionTable` suites and `check-kernel-profile.sh` on all three targets.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 151, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
