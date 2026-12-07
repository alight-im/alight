import DocKit

/// DocKit conversion of `AA-045` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-045 — tarwin-stack-depth-aarch64 measures compiled Swift as it measures assembly: from the…", path: "tarwin/decisions/aa/aa-045-tarwin-stack-depth-aarch64-measures-compiled-swift-as-78b37312")
enum DecisionAA045TarwinStackDepthAarch64MeasuresCompiled78B37312 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarwin-stack-depth-aarch64` measures compiled Swift as it measures assembly: from the linked image, with no call graph emitted by the compiler. `tests/check-stack-depth.sh` holds the live-translation probe image (this package and kcore as Embedded Swift kernel objects, linked in the upper half with `Entry.S`) to the 80% budget. A symbol the link script defines relative to an executable section but outside its address range (the physical entry of an image linked high and loaded low) marks no function. An indirect call into code that is no function of the image is stated as `external <symbol> <bytes>`, which charges `<bytes>` to the caller's frame; `calls` still needs at least one callee, so an indirect call cannot be exempted by an empty target list.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.3 asks for the depth of every path from the call graph. The linked image is the only place where the frames the optimizer actually chose, outlined fragments, merged functions and assembly meet, so a graph taken from SIL would not describe what runs. The tool had only been run on assembly linked low and trapped on the first upper-half image because of the out-of-section entry symbol.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2368, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
