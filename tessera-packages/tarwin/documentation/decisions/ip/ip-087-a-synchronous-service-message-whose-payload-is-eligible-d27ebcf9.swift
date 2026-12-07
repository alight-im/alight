import DocKit

/// DocKit conversion of `IP-087` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-087 — A synchronous service message whose payload is eligible for §16.1 copy-on-write…", path: "tarwin/decisions/ip/ip-087-a-synchronous-service-message-whose-payload-is-eligible-d27ebcf9")
enum DecisionIP087ASynchronousServiceMessageWhosePayloadD27EBCF9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A synchronous service message whose payload is eligible for §16.1 copy-on-write transfer is never copied whole into the immutable byte capture first. `KernelServiceContext` validates the user range, reads only the three-word wire header for transaction routing and validation, and passes a `ServiceMessage` whose logical `byteCount` is the message size while its captured bytes are just that header; the transfer owner captures the payload pages inside the channel write. A `ServiceMessage` without copy-on-write transfer still has `byteCount == bytes.count`, and register-path inline delivery requires that complete representation. The context writes its mutated transfer owner back when a start, reply or fused reply-and-receive finishes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        IP-086 made the copy-on-write endpoint available but still paid one full kernel copy before the zero-copy capture, contradicting the performance object of §16.1 and doubling large synchronous-call cost. The asynchronous call path already routes from the header alone; giving the synchronous path the same shape preserves wire validation and ownership while leaving payload bytes in user memory until the snapshot. Inline delivery cannot use a partial prefix, so its complete-message invariant is explicit. `ServiceContextTests.testLargeAlignedCallsAndRepliesAreSnapshottedWithoutAPayloadPrecapture` proves both kernel call halves choose the partial-header form for a 16 KiB payload rather than asking the memory owner to capture that payload immutably; the existing IP-086 tests prove snapshot contents, release and completion through the channel engine.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2697, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
