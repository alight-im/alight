import DocKit

/// DocKit conversion of `NET-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-001 — Reassembly keeps one bounded cache per interface generation, keys IPv4/IPv6 fragments…", path: "tarwin/decisions/net/net-001-reassembly-keeps-one-bounded-cache-per-interface-68449056")
enum DecisionNET001ReassemblyKeepsOneBoundedCachePer68449056 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Reassembly keeps one bounded cache per interface generation, keys IPv4/IPv6 fragments by full tuple, rejects differing overlaps and never refreshes the original deadline. Exact duplicates are idempotent; cache-full fragments are dropped without evicting existing state.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        IP fragments are untrusted input. Rejecting overlap ambiguity and bounding first-seen lifetime prevents cache-pinning and byte-confusion attacks before transport demux.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 569, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
