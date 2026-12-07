import DocKit

/// DocKit conversion of `NET-114` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-114 — TCP listener backlog and promotion memory are owner-supplied.", path: "tarwin/decisions/net/net-114-tcp-listener-backlog-and-promotion-memory-are-owner-09acda25")
enum DecisionNET114TcpListenerBacklogAndPromotionMemory09ACDA25 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TCP listener backlog and promotion memory are owner-supplied. The listener's half-open and join-reset tables are formatted in caller-pinned fixed words measured by `storageWords(backlog:)` under composition-drawn hash keys; hosted creation allocates exactly that storage outside the kernel profile and the ownership bit decides whether destruction releases it. `TcpListener.inputPromoting` takes a nonescaping composition factory that creates the promoted connection over memory its owner already controls; the primitive listener allocates nothing and remains in the kernel-profile compile set. `TcpFastOpenAuthority` is likewise only the issue/valid operations over composition-owned key memory, with array-keyed cookies adapted in hosted code. `TcpListenerHosted.swift` preserves the hosted surface by allocating the exact fixed-table backlog storage and one slab per connection outside the profile. A nil factory commits nothing: an ordinary handshake remains retryable, while Fast Open promotion memory is created before the SYN/ACK so the peer is never answered into a half-established connection.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        NET-111 made each connection's slab ownership explicit, but the listener still hid backlog-table growth and promotion allocation inside the transport primitive. That both blocked the kernel profile and made failure ordering unsafe: once a Fast Open SYN/ACK is emitted, the peer can complete a connection the kernel failed to create. Measuring backlog tables into caller memory removes the last growable storage from the primitive, and making promotion a composition factory puts table-owned slab memory at the exact commit point while preserving the hosted allocation surface. Tests: `TcpListener` targeted suites and `check-kernel-profile.sh` on all three targets.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 155, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
