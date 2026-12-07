import DocKit

/// DocKit conversion of `GP-022` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-022 — A paravirtual-user-queue ring object is one serialized role endpoint, not a symmetric…", path: "tarwin/decisions/gp/gp-022-a-paravirtual-user-queue-ring-object-is-one-e59086b1")
enum DecisionGP022AParavirtualUserQueueRingObjectE59086B1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A paravirtual-user-queue ring object is one serialized role endpoint, not a symmetric view of the shared positions. Construction names producer or consumer; using the other direction is malformed. The endpoint privately records its own last published position and the highest peer position it has observed. Every operation requires exact equality for the owned position and non-regression for the peer position in addition to the canonical `consumer <= producer <= consumer + capacity` relation. Opening an already initialized ring adopts its current canonical positions, making quiescent ownership transfer possible; it does not make a second live owner of one role valid. Regression that is rewound before any endpoint observes the advanced state is indistinguishable from that state never having occurred, so detectable corruption is defined at an endpoint operation boundary and latched in that endpoint; the lane owner remains responsible for queue quarantine and drain.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        MosaicDisplay and Ember.md section 29.4 make ring positions monotonic and corruption quarantining, but do not specify how an endpoint remembers monotonicity across operations when both positions occupy shared memory. Instantaneous ordering alone accepted a backwards or externally rewritten position whenever the rewritten pair still satisfied the capacity window. Private endpoint state is fixed, allocation-free and sufficient for the detectable cases: the owner serializes its own publication, while peer batch progress remains legal. Latching the endpoint preserves the rule that corruption is never repaired by rewriting shared bytes, while lane-level resource drain remains composition policy rather than byte-transport policy.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1295, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
