import DocKit

/// DocKit conversion of `EV-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EV-001 — Event endpoint publication is total even on a composition error that defeats its capacity preflight.", path: "tarwin/decisions/ev/ev-001-event-endpoint-publication-is-total-even-on-a-14ec4c8e")
enum DecisionEV001EventEndpointPublicationIsTotalEven14EC4C8E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Event endpoint publication is total even on a composition error that defeats its capacity preflight. A failed move-installation drops the unpublished grant, closes any first endpoint name before it can escape the locked publication edge, restores both endpoints' pre-publication signal words, and returns `.limit`; event resolution likewise drops its temporary pin without a kernel trap. The normal preflight still makes that rollback unreachable in a correct composition.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Kernel object construction must fail closed without panic: a trap in publication would turn a local fixed-capacity or registry corruption failure into a system-wide reset, while a partially installed pair would publish capability and signal state for an object creation that did not succeed. The creator references retained by the registry make destruction through these rollback drops impossible, so the no-op retirement closures do not hide a reachable object-lifetime transition. Test: `EventEndpointsTests.testPairPublicationFailureIsAtomic`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 98, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
