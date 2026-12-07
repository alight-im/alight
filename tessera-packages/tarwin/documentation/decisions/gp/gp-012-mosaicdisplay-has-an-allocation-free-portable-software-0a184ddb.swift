import DocKit

/// DocKit conversion of `GP-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-012 — MosaicDisplay has an allocation-free portable software provider beside the hosted Metal provider.", path: "tarwin/decisions/gp/gp-012-mosaicdisplay-has-an-allocation-free-portable-software-0a184ddb")
enum DecisionGP012MosaicdisplayHasAnAllocationFreePortable0A184DDB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        MosaicDisplay has an allocation-free portable software provider beside the hosted Metal provider. It executes profile-1 clear and complete-image blit synchronously into caller-owned linear BGRA8 backing after validating the copied command, authenticated client, exact dimensions and disjoint source/target backing; completion still passes through the distinct rendered/compositor-copy/released states. Its opaque compositor validates the whole bounded transaction (at most 256 layers), including compositor ownership, exact backing size, output aliasing and duplicate surfaces before touching output bytes, then clears black and copies layers back-to-front with signed clipping.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The profile requires the named operations and ownership phases but does not require hardware acceleration. A synchronous software provider gives every architecture an executable reference for byte-for-byte comparison against accelerated backends without introducing shader execution or allocation into the paravirtual path; keeping the completion phases separate prevents synchronicity from collapsing GPU completion into compositor release.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1285, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
