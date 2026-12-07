import DocKit

/// DocKit conversion of `LD-122` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-122 — The pager names a loaded image instance in the kernel's code-signing table (SE-056) for…", path: "tarwin/decisions/ld/ld-122-the-pager-names-a-loaded-image-instance-in-c4f9132f")
enum DecisionLD122ThePagerNamesALoadedImageC4F9132F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The pager names a loaded image instance in the kernel's code-signing table (SE-056) for its whole life: `ProtectedCodeSigningTable.name(image:train:)` once the image is admitted (state `loading`, nothing published), `markExecutable` after its relocated data is read-only (§7.2 step 3), `NativeExecutableSegment.prepareProtected(pageRVA:frame:witnesses:reference:table:writer:pages:)` on every page-in, `unload` when the last mapping is gone. A page that fails verification marks the instance `invalid` through the gate; when the gate refuses because another CPU already marked the same instance invalid, the result is still `invalidated`; when the gate cannot make the store the page is refused and the result `invalidatedUnrecorded` carries the gate's outcome.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LD-120 defined the single-record form; the table form is what a kernel with many loaded images uses, and §25.3 rule 2 (invalid is permanent for the instance, a reload is a new instance) needs the instance named by slot and generation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1642, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
