import DocKit

/// DocKit conversion of `ST-088` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-088 — A hosted removable server whose protocol ends is terminal mount state, never a silent ring.", path: "tarwin/decisions/st/st-088-a-hosted-removable-server-whose-protocol-ends-is-960610ea")
enum DecisionST088AHostedRemovableServerWhoseProtocol960610EA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A hosted removable server whose protocol ends is terminal mount state, never a silent ring. Client pushes and pops refuse it; explicit or first-access withdrawal proves the worker's synchronous terminal end, releases its ring allocation exactly once and removes the exact two-part incarnation/ordinal launch identity from `HostedRemovableHotplug` ownership, so a later medium change or removal cannot stop or report that incarnation again. Live workers still leave the supervisor only through its stop hook.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Hotplug ownership, ring lifetime and endpoint access are serialized across asynchronous server termination, while the storage contract does not say how an in-process composition retires a server that has already ended. Treating it as active would let a later medium event stop one incarnation twice or report a dead ring as if it were still mounted; treating removal as permission to skip the worker's synchronous stop would race memory release. The two-part identity keeps a stale ordinal report from withdrawing a later incarnation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 81, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
