import DocKit

/// DocKit conversion of `QE-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "QE-002 — The guest image of the harness links tarboot's sources unmodified and calls tarboot's…", path: "tarwin/decisions/qe/qe-002-the-guest-image-of-the-harness-links-tarboot-0e6ab062")
enum DecisionQE002TheGuestImageOfTheHarness0E6AB062 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The guest image of the harness links tarboot's sources unmodified and calls tarboot's public firmware interface in the order of `enterMeasuredKernelOnUEFI`; every verdict is tarboot's. It stops and powers off at the first refusal and never continues a boot the production composition would refuse. The host evaluator only names which section 5.2 minimum an observed firmware misses.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        tarboot is a library with no firmware entry point of its own, so a harness image is needed to start it; keeping decisions out of that image keeps the result evidence about tarboot rather than about the harness.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2308, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
