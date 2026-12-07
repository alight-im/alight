import DocKit

/// DocKit conversion of `EX-198` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-198 — A blocking syscall's completion, timeout, cancellation and termination race is resolved…", path: "tarwin/decisions/ex/ex-198-a-blocking-syscall-s-completion-timeout-cancellation-and-07457eaf")
enum DecisionEX198ABlockingSyscallSCompletionTimeout07457EAF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A blocking syscall's completion, timeout, cancellation and termination race is resolved by one exactly-once seq-cst park-state claim. The first non-pending claimant owns the user-visible outcome, and a late event is discarded rather than producing a second completion or mutating the result.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 9, 10 and 11 require exact once-only completion ordering but do not name the kernel-internal arbitration. An atomic fixed-word claim gives constant-time behavior, no allocation and a total race winner without scanning wait queues.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2957, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
