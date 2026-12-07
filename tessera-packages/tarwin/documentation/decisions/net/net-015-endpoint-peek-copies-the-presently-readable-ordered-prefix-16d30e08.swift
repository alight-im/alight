import DocKit

/// DocKit conversion of `NET-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-015 — Endpoint Peek copies the presently readable ordered prefix or queued datagrams without…", path: "tarwin/decisions/net/net-015-endpoint-peek-copies-the-presently-readable-ordered-prefix-16d30e08")
enum DecisionNET015EndpointPeekCopiesThePresentlyReadable16D30E08 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Endpoint Peek copies the presently readable ordered prefix or queued datagrams without consuming them, and batched Peek reads inspect successive queue positions rather than repeating the head. A datagram Peek never uses the direct registered-ring path because direct completion consumes the mailbox unit it writes. Peek does not advance TCP receive-window state, multipath data acknowledgment or EndpointInfo byte counters; only a later consuming receive does. WaitAll on a stream waits for full vector capacity only until end-of-input, which releases a short final read rather than blocking forever; on datagrams it never joins atomic messages.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §15.2 names Peek and WaitAll but does not spell out their interaction with atomic datagrams, close, direct receive or accounting. These are the established non-consuming peek semantics, while preserving Tarwin's zero-copy fast path for consuming receives. Counting only consumption keeps EndpointInfo a measure of unique application-consumed payload rather than repeated inspections of the same byte, and releasing a final short WaitAll read is the only behavior compatible with a stream whose peer cannot write again.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 581, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
