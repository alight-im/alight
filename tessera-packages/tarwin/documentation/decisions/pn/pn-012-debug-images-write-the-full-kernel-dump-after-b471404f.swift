import DocKit

/// DocKit conversion of `PN-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "PN-012 — Debug images write the full kernel dump after the panic record and before the reset; a…", path: "tarwin/decisions/pn/pn-012-debug-images-write-the-full-kernel-dump-after-b471404f")
enum DecisionPN012DebugImagesWriteTheFullKernelB471404F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocText(#"""
        Debug images write the full kernel dump after the panic record and before the reset; a failure in the dump does not prevent the reset. Release images never call the dump writer.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references")

        DocText(#"""
        §28.4. The record is small and must be safe first; the dump is best effort.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2776, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row is the canonical source until the DocKit pipeline renders the converted tree end-to-end.
        """#)
    }
}
