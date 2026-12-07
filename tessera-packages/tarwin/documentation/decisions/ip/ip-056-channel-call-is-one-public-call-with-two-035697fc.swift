import DocKit

/// DocKit conversion of `IP-056` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-056 — Channel.call is one public call with two forms chosen by its port word.", path: "tarwin/decisions/ip/ip-056-channel-call-is-one-public-call-with-two-035697fc")
enum DecisionIP056ChannelCallIsOnePublicCall035697FC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Channel.call` is one public call with two forms chosen by its port word. A handle name is never zero, so a zero port word (with a zero key) selects the blocking form and anything else the asynchronous form of IP-054. The blocking form returns the reply's byte count and handle count; `BufferTooSmall` carries the reply's byte count as its detail. The request's transaction is the one in its header, and a transaction that already has a direct or blocked call on the same service is refused with `InvalidArgument`, as the asynchronous form refuses it. The call first tries the direct switch (IP-008); otherwise the request is queued and the caller is recorded as its blocked waiter (IP-050), with room for that record checked before anything is sent (`ShouldWait` when there is none). A direct reply is delivered into the first 128 bytes and four handle slots of the caller's own response output, so a register-path reply is not copied again. Every other reply travels as an ordered message on the caller's end of the channel (IP-048), and a reply to a queued call is sent there only while a thread is still blocked on it; otherwise it is not delivered. The caller takes its reply only from the head of its end: a message there that is not its reply stays queued, in order and with its handles, and the caller waits behind it. A reply that does not fit the response output or the caller's handle table ends the call with `BufferTooSmall` or `TooManyHandles` and stays queued for a channel read. The reply is looked for before the wait's end is acted on, so a reply that arrived together with the deadline or a cancellation is the result; a direct call whose donation ended with no reply, no closed peer and no passed deadline (its server thread exited) ends with `Cancelled`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 16.4 rule 2 defines `Channel.call` as sending and waiting, section 16.3 and IP-054 give the same call an asynchronous completion on a port, and the generated call catalogue has one number for it. Selecting by an operand that cannot be a valid handle keeps one call number and one wire shape and needs no flag word. Section 16.1 makes a channel an ordered queue, so taking a reply from the middle of it, or dropping what is ahead of it, would reorder or lose messages another reader of the end is entitled to; waiting behind the head keeps the order and loses nothing, at the cost that a process which mixes blocking calls with unread events on one end must read them. Section 16.5 requires the reply to a cancelled call to be discarded, which for a queued call is decided where the blocked waiter is recorded. Checking the waiter table before sending avoids a queued request whose caller cannot be found by its reply.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1786, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
