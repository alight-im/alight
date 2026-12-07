import DocKit

/// DocKit conversion of `GP-072` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-072 — A presentation backend publishes its exact copy-source texture profile as…", path: "tarwin/decisions/gp/gp-072-a-presentation-backend-publishes-its-exact-copy-source-d8a5e94d")
enum DecisionGP072APresentationBackendPublishesItsExactD8A5E94D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A presentation backend publishes its exact copy-source texture profile as `KMetalTextureRequirement`: optional width, height, depth, layer, mip-level, sample-count, format, layout and compression facts, where a nil fact is unconstrained and compression `0` is an exact uncompressed requirement. `KMetalPresentationQueue` refuses a source whose admitted metadata differs before reservation, encoding, doorbell notification or publication. MosaicDisplay profile 1 names its family tokens `KMetalTvGpuTextureProfile.bgra8Unorm` and `.linear` (both 1) and requires an uncompressed two-dimensional texture with one layer, one mip level, one sample and the drawable's dimensions.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 22.7 rule 4 makes format, dimensions, sample count, usage and layout exact and section 22.5 rule 3 requires format validation before publication, but neither defines a cross-family enumeration of texture formats or layouts. A family-stated requirement keeps the tokens family-private while making the comparison part of the reusable queue instead of a voluntary backend check. The paravirtual profile already permits only linear BGRA8 copies, so assigning it family tokens 1/1 fixes that meaning without claiming a universal KMetal pixel-format taxonomy. `KMetalPresentationQueueTests` covers refusal of every differing metadata fact with nothing submitted, and the paravirtual test proves a wrong-format texture never reaches the ring.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2745, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
