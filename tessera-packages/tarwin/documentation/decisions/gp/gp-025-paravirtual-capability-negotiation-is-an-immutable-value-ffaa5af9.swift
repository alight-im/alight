import DocKit

/// DocKit conversion of `GP-025` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-025 — Paravirtual capability negotiation is an immutable value proof produced once at context setup.", path: "tarwin/decisions/gp/gp-025-paravirtual-capability-negotiation-is-an-immutable-value-ffaa5af9")
enum DecisionGP025ParavirtualCapabilityNegotiationIsAnImmutableFFAA5AF9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Paravirtual capability negotiation is an immutable value proof produced once at context setup. Version-1 capability bits are exact: `mosaicDisplay1` includes linear BGRA8 clear/blit/present without scaling, blending, compression, shader execution, protected content, video, SVA or sparse binding; `userModeQueue` and context-isolated counters are separate bits, and every unknown bit is invalid. The trusted snapshot also carries per-direction maximum ring capacities for one device epoch. Negotiation accepts only profile version 1, requires the MosaicDisplay/user-mode baseline, rejects requested bits absent from the snapshot, bounds both fixed capacities and binds the authenticated client, context, device epoch, exact feature subset and geometry. Endpoint constructors consume this proof rather than capacity arguments, and both the guest presentation channel and software device lane re-check that their authenticated grant has the same client, context and epoch.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Ember.md sections 2, 26 and 31 require exact immutable epoch capabilities, failure rather than silent feature fallback and explicitly negotiated additive profiles, while section 29.4 requires queue geometry negotiated at context setup rather than read from writable memory. The specification does not assign a bit representation or say where the proof is enforced. A small exact bitset is sufficient for the first paravirtual profile because omitted feature families have no representation and therefore cannot be accidentally emulated. Making the endpoints and lanes consume the same immutable negotiation closes the prior raw-geometry bypass without inventing a wire capability or letting a local surface grant cross an epoch; matching the two endpoint proofs remains the trusted setup composition because ring bytes intentionally carry no geometry or authority.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1298, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
