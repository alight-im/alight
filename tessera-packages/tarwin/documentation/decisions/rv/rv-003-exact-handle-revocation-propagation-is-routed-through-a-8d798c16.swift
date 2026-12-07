import DocKit

/// DocKit conversion of `RV-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "RV-003 — Exact-handle revocation propagation is routed through a fixed process/handle index…", path: "tarwin/decisions/rv/rv-003-exact-handle-revocation-propagation-is-routed-through-a-8d798c16")
enum DecisionRV003ExactHandleRevocationPropagationIsRouted8D798C16 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Exact-handle revocation propagation is routed through a fixed process/handle index rather than by scanning objects. One route records the owning object koid and operation count for each exact process/handle pair with operations in flight; admission is one reserve-publish-or-roll-back transaction, close uses a read-only edge lookup and then withdraws the route under the object operation lock as part of the propagation scan, replacement uses a read-only edge and settles each selectively cancelled completion, and transfer mutates no route because already admitted operations retain their original owner, handle and completion destination. Routers are externally serialized and may be sharded by the same exact-handle hash; a shard is a bounded leaf critical section that an edge releases before waiting for the object operation lock, so admission may take it beneath that object lock without a lock-order cycle.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §9.3 and LibTessera §3.5 require exact cancellation but do not say how a table edge finds the object that owns matching in-flight operations. A scan of every object violates the kernel's scale rule, while putting object identity in the user-visible handle would weaken the handle-table contract. Exact routing follows from handle uniqueness inside a process; counting operations rather than storing one route per operation keeps the index proportional to distinct active capabilities. The reserve/publish/rollback boundary is needed because route capacity and object-operation capacity are both finite fixed resources. Tests: `RevocationRouterTests`; scale evidence in `RevocationPerformanceTests.testExactHandleRouteBenchmarkAtScale`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3051, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
