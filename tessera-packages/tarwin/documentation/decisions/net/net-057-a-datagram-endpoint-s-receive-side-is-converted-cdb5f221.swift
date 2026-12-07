import DocKit

/// DocKit conversion of `NET-057` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-057 — A datagram endpoint's receive side is converted to the kernel profile.", path: "tarwin/decisions/net/net-057-a-datagram-endpoint-s-receive-side-is-converted-cdb5f221")
enum DecisionNET057ADatagramEndpointSReceiveSideCDB5F221 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A datagram endpoint's receive side is converted to the kernel profile. `DatagramBinding` is an inline value (addresses as `NetAddress`, nil for unbound); its joined groups (`DatagramGroups`, at most 64) and posted receives (`ReceivePosts`) live in words the owner passes on each call. Messages waiting for a reader are held by `MessageRing`: payload bytes in one byte ring the owner supplies and a five-word record per message (start, length, source, receive time) in its words; a message may lie in two pieces at the wrap and is read as such, and a ring that lacks a slot or bytes refuses. Registered direct destinations are `DirectReceiveList`, entries in the owner's words found by token through a `WordMap`; the write itself is a closure the caller passes at input (`fill(token, bytes)`), never stored. Registrations and completions not yet collected share the list's capacity, so a caller that never collects its completions is refused further registrations instead of growing the list. The destination is chosen as before (the oldest that holds the message whole, else the oldest, which truncates) by walking registrations oldest first; the walk is bounded by the endpoint's packet slots and ends at the first registration when it fits. `admitMessage` is the one admission rule for datagram and raw endpoints. Multicast hop selection judges the destination by its own family, so an IPv4 multicast destination sent from a dual-stack IPv6 endpoint takes the multicast TTL. `UdpEndpoint`, `DatagramPeer` and `MessageQueue` are the growing forms the mailboxes use until they are converted; `MessageQueue` grows its byte ring on demand up to the receive budget.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §21.1 puts UDP in the kernel; the kernel profile requires fixed storage (NET-036). The old mailbox allocated an array per held datagram and per source address and kept completions in an unbounded array. One byte ring makes holding a message one copy with no allocation and makes the bytes held exactly the receive budget. Passing the write at input keeps escaping closures out of converted state. The old hop selection judged a destination by the endpoint's family, so an IPv4 multicast destination of a dual-stack IPv6 endpoint took the unicast hop limit.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references-1")

        DocMarkdown(#"""
        21.1, 21.2, 8.2, 36
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1960, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
