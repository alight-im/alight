import DocKit

/// DocKit conversion of `EX-140` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-140 — A thread made by Thread.create starts at its creator's QoS, lowered to the job's…", path: "tarwin/decisions/ex/ex-140-a-thread-made-by-thread-create-starts-at-b295cb64")
enum DecisionEX140AThreadMadeByThreadCreateB295CB64 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A thread made by `Thread.create` starts at its creator's QoS, lowered to the job's ceiling and never the realtime class.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The call carries no QoS. Inheriting matches what a program expects of a helper thread; a deadline reservation is admitted per thread (section 12.3), so it cannot be inherited.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 930, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
