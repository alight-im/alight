import DocKit

/// DocKit conversion of `GP-016` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-016 — MosaicGrant carries both the client process identity and the authenticated GPU context…", path: "tarwin/decisions/gp/gp-016-mosaicgrant-carries-both-the-client-process-identity-and-15c5c984")
enum DecisionGP016MosaicgrantCarriesBothTheClientProcess15C5C984 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        MosaicGrant carries both the client process identity and the authenticated GPU context identity; surface uniqueness is the pair `(context, surface)`, never the wire-local surface integer alone. MetalSurfaceCommand, MosaicHit, imported surfaces and hosted registry keys propagate the same trusted triple, while the wire encoding remains context-free because only the prebound channel grants it meaning. Software revocation and indeterminate presentation retain the exact accepted command as outstanding drain evidence rather than freeing or hiding it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        MosaicDisplay makes surface IDs local to an authenticated context. Using only the integer in compositor duplicate detection either confused same-numbered surfaces in different contexts or required backing overlap as a false proxy. The specification does not define the registry representation, so the grant carries the context identity explicitly; carrying it through command metadata, hit results and host registries prevents the context from being dropped at the first integration boundary. Retaining the exact command on terminal uncertainty implements the required drain/failure ownership without inventing a retry.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1289, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
