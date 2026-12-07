import DocKit

/// DocKit conversion of `EX-075` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-075 — A worker-managed MPTCP session binds its initial local address to ID zero and reuses…", path: "tarwin/decisions/ex/ex-075-a-worker-managed-mptcp-session-binds-its-initial-244a47de")
enum DecisionEX075AWorkerManagedMptcpSessionBinds244A47DE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A worker-managed MPTCP session binds its initial local address to ID zero and reuses one stable ID for each additional local source address in active JOINs, passive JOIN replies and ADD_ADDR. Conflicting explicit advertisements and exhausted ID space are rejected; IDs stay reserved after REMOVE_ADDR. Both active and passive JOINs draw single-use nonces from the same session stream.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 sections 3.2 and 3.4.1 require an address ID to identify one source address and make the initial ID zero. A listener-wide fixed ID or a fresh ID per subflow breaks address correlation, while reusing a withdrawn ID before removal is fully reconciled can misidentify an existing path.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 767, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
