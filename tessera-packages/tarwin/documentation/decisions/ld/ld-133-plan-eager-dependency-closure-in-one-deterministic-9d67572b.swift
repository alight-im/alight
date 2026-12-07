import DocKit

/// DocKit conversion of `LD-133` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-133 — Plan eager dependency closure in one deterministic dependency-before-dependent order…", path: "tarwin/decisions/ld/ld-133-plan-eager-dependency-closure-in-one-deterministic-9d67572b")
enum DecisionLD133PlanEagerDependencyClosureInOne9D67572B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Plan eager dependency closure in one deterministic dependency-before-dependent order after every image and module edge has been authenticated. Already-loaded exact images stay in the graph but are reused rather than loaded or initialized again; dependency cycles are rejected with no partial load because eager binding has no order that satisfies every edge. Edge input is canonicalized by `(dependency, dependent)` so planning is linear in graph size and independent of scan order.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §7.2 requires eager binding against images already loaded or frameworks loaded in turn but does not define closure ordering, reuse or cycles. A deterministic topological order is the only order that makes every import available before its dependent; rejecting cycles is the safest reading because a partially initialized cycle would violate eager binding, and canonical adjacency preserves the repository's scale rule.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1119, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
