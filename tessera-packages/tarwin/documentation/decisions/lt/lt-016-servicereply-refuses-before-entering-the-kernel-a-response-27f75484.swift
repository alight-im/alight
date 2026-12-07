import DocKit

/// DocKit conversion of `LT-016` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-016 — serviceReply refuses, before entering the kernel, a response shorter than a header, one…", path: "tarwin/decisions/lt/lt-016-servicereply-refuses-before-entering-the-kernel-a-response-27f75484")
enum DecisionLT016ServicereplyRefusesBeforeEnteringTheKernel27F75484 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `serviceReply` refuses, before entering the kernel, a response shorter than a header, one whose header carries another transaction, lacks RESPONSE or carries EVENT, or exceeds the channel's byte or handle limit; `serviceReceive` refuses a buffer shorter than a header and offers at most the channel's limits as capacity.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        These are the kernel's own refusals (§16.4); making them locally saves the trap and keeps the error the same.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2188, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
