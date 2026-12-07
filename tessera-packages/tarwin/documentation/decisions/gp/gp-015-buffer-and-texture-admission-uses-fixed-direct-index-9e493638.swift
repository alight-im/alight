import DocKit

/// DocKit conversion of `GP-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-015 — Buffer and texture admission uses fixed direct-index resource tickets tagged in their…", path: "tarwin/decisions/gp/gp-015-buffer-and-texture-admission-uses-fixed-direct-index-9e493638")
enum DecisionGP015BufferAndTextureAdmissionUsesFixed9E493638 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Buffer and texture admission uses fixed direct-index resource tickets tagged in their upper nibble (`0xa`, disjoint from context tickets), 48-bit generations and 12-bit slot indexes. Creation composes a live context proof, charged allocation identity and process, exact object-local memory extent, device-local Memory-object identity when applicable, explicit usage bits and operation-class authority. Rendering and blit usage require render class, video reference requires decode or encode class, and protected usage requires protected class. Texture metadata is retained exactly in fixed slots while layout/compression format interpretation and byte-extent calculation remain family-validated driver facts. Command use resolves the ticket again against the same context and requires every requested usage bit; exact removal requires positive drain evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Ember.md sections 9 and 32 require explicit object capabilities and use-time entitlement denial but do not define kernel object ticket layout or the mapping from usage bits to operation classes. The tagged direct-index representation avoids context/resource type confusion and scans without trusting client-local IDs. The usage-to-class mapping is the narrowest available mapping in the section-32 class set; family-specific layout interpretation cannot be portable kernel policy, but retaining the validated metadata lets command validation compare the same admission facts rather than trusting mutable client memory.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1288, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
