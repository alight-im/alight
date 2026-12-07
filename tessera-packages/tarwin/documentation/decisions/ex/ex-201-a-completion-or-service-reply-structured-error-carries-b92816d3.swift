import DocKit

/// DocKit conversion of `EX-201` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-201 — A completion or service-reply structured Error carries exactly the flags its code…", path: "tarwin/decisions/ex/ex-201-a-completion-or-service-reply-structured-error-carries-b92816d3")
enum DecisionEX201ACompletionOrServiceReplyStructuredB92816D3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A completion or service-reply structured Error carries exactly the flags its code implies: audit for the five policy failures, backend for `Internal`, retryable for `ShouldWait` and `Busy`, and no other flags. Flags are therefore bits 48...63 of the first error word, distinct from the syscall status word where those bits must be zero. In a completion, an error also requires `result0` to be zero; a success requires the detail word to be zero. Completion kind values follow the train ABI exposed by LibTessera (`power` 9, `service` 10, `device` 11) and only the `more` completion flag is known.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera defines each flag as an implication of its error class, not as free provider metadata, so accepting omitted or invented flags would make one wire error ambiguous. The completion `result0` rule is the handle-publication rule of section 5.2. The public LibTessera implementation is the train's completion-kind numbering authority where an older design document's labels disagree; the edge validator must match the ABI actually exposed to callers. Validation remains fixed-size word comparison (`CompletionExactnessBenchmarks`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3014, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
