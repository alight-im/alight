import DocKit

/// DocKit conversion of `FZ-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-001 — The negative-input harnesses live in one package, conformance/fuzz, that depends on…", path: "tarwin/decisions/fz/fz-001-the-negative-input-harnesses-live-in-one-package-9404ce0c")
enum DecisionFZ001TheNegativeInputHarnessesLiveIn9404CE0C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The negative-input harnesses live in one package, `conformance/fuzz`, that depends on each kernel package only through its public products and judges it with an oracle written independently from the specification text (an accepted image is re-checked against every §7.1 rule; a delivered system call is compared word for word with the §10.2 table). The harness never imports a package `@testable` and never reuses the implementation's own validators as its oracle.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §34.1 asks for tampered and invalid inputs on every suite. An oracle that calls the code under test agrees with it by construction and finds only crashes; an independent restatement also finds accepted inputs the specification forbids.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2300, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
