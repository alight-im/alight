import DocKit

/// DocKit conversion of `FZ-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-003 — A run is a pure function of its seed (SplitMix64, no clock, no address-dependent…", path: "tarwin/decisions/fz/fz-003-a-run-is-a-pure-function-of-its-49162c5e")
enum DecisionFZ003ARunIsAPureFunction49162C5E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A run is a pure function of its seed (SplitMix64, no clock, no address-dependent state); one execution in sixteen is evaluated twice and a differing verdict is reported as `nondeterministic`. Counterexamples are printed as hexadecimal and replayed with `tarwin-fuzz --target T --replay HEX`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A malformed input that is refused on one run and accepted on another is itself a kernel defect, and a counterexample that cannot be replayed cannot be fixed.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2302, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
