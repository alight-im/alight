import DocKit

/// DocKit conversion of `LT-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-012 — Calls the specification mentions outside the 135-call index (process termination watch…", path: "tarwin/decisions/lt/lt-012-calls-the-specification-mentions-outside-the-135-call-a770a43b")
enum DecisionLT012CallsTheSpecificationMentionsOutsideTheA770A43B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Calls the specification mentions outside the 135-call index (process termination watch, kernel log text, debugger attach) and GPU fence or DeviceKit private-bank calls are not part of this surface.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §31 gives LibTessera no fence type and the private banks belong to drivers and services (EX-002, EX-005); the others are delivered through objects and channels this surface already exposes (`Object.waitAsync`, the Debug service).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2184, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
