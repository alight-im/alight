import DocKit

/// DocKit conversion of `IP-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-005 — Asynchronous Channel.call matching is a bounded per-endpoint transaction table supplied…", path: "tarwin/decisions/ip/ip-005-asynchronous-channel-call-matching-is-a-bounded-per-fb91f191")
enum DecisionIP005AsynchronousChannelCallMatchingIsAFB91F191 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Asynchronous `Channel.call` matching is a bounded per-endpoint transaction table supplied with fixed slot storage by its owner. The table matches only nonzero response transaction ids, rejects duplicate live ids, uses generation-checked cancellation tokens, and returns timeout, port/key cancellation and peer-close victims one at a time. Response-byte copying, handle installation and completion construction remain with the syscall provider, which owns the user memory and handle tables.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 10.5 requires many outstanding calls and exact transaction matching but does not fix an outstanding-call quota or say where response copying lives. Caller-supplied fixed storage makes the quota explicit and avoids unbounded kernel buffering. Removing the transaction before provider-side copying gives timeout, cancellation and peer close one winner without making the matcher depend on process memory or handle-table internals.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 681, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
