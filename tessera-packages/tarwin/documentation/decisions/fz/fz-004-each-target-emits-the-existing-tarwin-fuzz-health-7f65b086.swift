import DocKit

/// DocKit conversion of `FZ-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-004 — Each target emits the existing tarwin-fuzz-health v1 prefix with key…", path: "tarwin/decisions/fz/fz-004-each-target-emits-the-existing-tarwin-fuzz-health-7f65b086")
enum DecisionFZ004EachTargetEmitsTheExistingTarwin7F65B086 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Each target emits the existing `tarwin-fuzz-health v1` prefix with key `<target>.negative-fuzz`; these keys are additional evidence and do not replace `syscall.continuous-fuzz` or `ring.continuous-fuzz`, which stay owned by the dispatcher and ring fuzzers.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        One capture format for every fuzzer keeps the acceptance parser single; reusing the two catalogued keys would let a different surface satisfy their requirement.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2303, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
