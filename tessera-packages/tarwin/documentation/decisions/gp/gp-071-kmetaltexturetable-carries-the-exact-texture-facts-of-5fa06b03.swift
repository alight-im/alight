import DocKit

/// DocKit conversion of `GP-071` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-071 — KMetalTextureTable carries the exact texture facts of Tarwin.md section 22.7 rule 4…", path: "tarwin/decisions/gp/gp-071-kmetaltexturetable-carries-the-exact-texture-facts-of-5fa06b03")
enum DecisionGP071KmetaltexturetableCarriesTheExactTextureFacts5FA06B03 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KMetalTextureTable` carries the exact texture facts of Tarwin.md section 22.7 rule 4: width, height, depth, layers, mip levels, sample count, nonzero family/KMetal format and memory-layout tokens, compression metadata (zero meaning uncompressed), and the same seven explicit usage bits as `GpuResourceUsage`. `renderTarget` and `presentSource` are KMetal-facing aliases of rendering and blit-source authority, not separate capabilities. Creation validates usage against the context's operation classes by the same intrinsic authority rule as the kernel resource registry: scanout, rendering and blit uses need render, video reference needs decode or encode, and protected usage needs protected; sharing alone carries no operation authority beyond a valid context. The table stores and compares the metadata exactly but does not interpret format, layout or compression values, which remain family-validated tokens.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 22.7 rule 4 requires those facts and usage capabilities but does not choose a cross-family enumeration of formats, layouts or compression schemes. Opaque nonzero tokens avoid inventing a universal taxonomy while preventing omission or mutation through client memory; family code remains responsible for support and meaning before admission. Sharing deliberately has no intrinsic operation class because export or import can accompany render, compute or video work, while every use with device execution authority keeps the narrower class. `KMetalPresentationQueueTests` covers exact preservation, zero/unknown refusal, usage authority and class-specific admission.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2744, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
