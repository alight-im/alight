import DocKit

/// DocKit conversion of `GP-075` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-075 — Lane negotiation and image registration on the tessera.tvgpu control page are atomic…", path: "tarwin/decisions/gp/gp-075-lane-negotiation-and-image-registration-on-the-tessera-d772c413")
enum DecisionGP075LaneNegotiationAndImageRegistrationOnD772C413 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Lane negotiation and image registration on the `tessera.tvgpu` control page are atomic evaluations of complete requests: the client writes every request field, then a store of 1 to `NEGOTIATE` or `REG_SUBMIT` either accepts the whole request or refuses it with nothing changed, and there is no partial or progressive application. Request registers are writable only while the lane is idle; a refused client rewrites them and evaluates again.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 22.5 rule 3 requires validation before publication and transport profile 1 fails negotiation rather than falling back, but a register file written field by field would otherwise admit half-written configurations as device evidence. One commit store makes the wire atomic, keeps refusal definite, and matches how the in-memory `TvGpuQueueNegotiation.negotiate` validates the complete request in one call. Ring memory stays client memory the device is given, never device-copied, because section 22.8 rule 5 requires the exact allocation to validate as one composition before publication.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1272, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
