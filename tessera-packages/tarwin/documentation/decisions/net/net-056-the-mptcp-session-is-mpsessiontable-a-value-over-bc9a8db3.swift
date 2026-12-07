import DocKit

/// DocKit conversion of `NET-056` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-056 — The MPTCP session is MpSessionTable, a value over records in words the owner supplies…", path: "tarwin/decisions/net/net-056-the-mptcp-session-is-mpsessiontable-a-value-over-bc9a8db3")
enum DecisionNET056TheMptcpSessionIsMpsessiontableABC9A8DB3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The MPTCP session is `MpSessionTable`, a value over records in words the owner supplies (five words each: a subflow, a local address identifier, an address observed for a peer identifier, an advertisement, a live identifier's address and port, or a withdrawn address); the words' length is the bound and a record is found by walking them. A subflow the words cannot hold is refused. When they are full, what a new subflow shows of its peer identifier's address replaces the oldest such record of that identifier. A withdrawn address that cannot be remembered, or a withdrawal after such a replacement, makes every address count as withdrawn from then on: a join then needs the exact port of a live identifier's subflow or of an advertisement. A join nonce is the draw's number under a keyed permutation of the 32-bit values (an eight-round Feistel network whose round function is SHA-256 over the seed and both keys), so nonces never repeat within a session and none is kept. `MpSession` is the growing form; `MpSessionRegistry` stays with it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §21.1 mandates MPTCP; RFC 8684 §3.2 asks for random join nonces and leaves address bookkeeping to the host. The kernel profile requires fixed storage (NET-036). The old session kept every nonce it drew in a set and every observed and withdrawn address in dictionaries, all growing for the life of a connection a peer controls. Failing toward the stricter join rule keeps REMOVE_ADDR's effect when history is lost; every join is still authenticated by HMAC.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references-1")

        DocMarkdown(#"""
        21.1, 8.2, 36
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1959, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
