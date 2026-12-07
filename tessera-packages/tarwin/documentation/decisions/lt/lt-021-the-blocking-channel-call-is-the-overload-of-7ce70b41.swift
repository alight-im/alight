import DocKit

/// DocKit conversion of `LT-021` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-021 — The blocking Channel.call is the overload of channelCall without port and key (words…", path: "tarwin/decisions/lt/lt-021-the-blocking-channel-call-is-the-overload-of-7ce70b41")
enum DecisionLT021TheBlockingChannelCallIsThe7CE70B41 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The blocking `Channel.call` is the overload of `channelCall` without `port` and `key` (words ten and eleven zero) and returns the reply's byte and handle counts. `channelRequest` is the request-reply transport on top of it: it accepts only a message with the `response` flag, the request's ordinal and the request's transaction identifier, throws the error an error reply carries, and returns the decoder positioned at the body.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §16.4 says LibTessera's RIDL channel transport chooses the synchronous call automatically for request-reply calls; the kernel selects the form by a zero port word (IP-056). A reply the kernel matched by transaction can still be a wrong message from a faulty server, and a generated client must not decode it as its method's result.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2193, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
