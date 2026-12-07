import DocKit

/// DocKit conversion of `RV-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "RV-004 — Close, replacement and destruction propagation use one object-edge coordinator.", path: "tarwin/decisions/rv/rv-004-close-replacement-and-destruction-propagation-use-one-60c80f96")
enum DecisionRV004CloseReplacementAndDestructionPropagationUse60C80F96 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Close, replacement and destruction propagation use one object-edge coordinator. Close performs the read-only exact route lookup before waiting for the object operation lock, withdraws the route inside that lock and scans exactly the owning object once; replacement keeps the route live and settles each rights-cancelled completion exactly once; object destruction settles every drained operation by the exact process/handle pair it used. The router shard lock is released before object-lock acquisition and retaken only for bounded route mutation inside it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §9.3 requires close and rights removal to revoke exactly the operations admitted through the affected capability without scanning unrelated objects, but the route index and object operation set are separate fixed registries. Compositions that hand-wire their order can either scan the wrong object, hold a router shard while waiting on an object lock, or settle a completion twice after close withdrawal. A shared edge coordinator makes the lock and accounting order exact while leaving object lookup and completion posting owned by the composition; a mutable completion sink crosses those nested lookups without an escaping closure or allocation. Tests: `RevocationRouterTests.testEdgeCoordinatorCloseWithdrawsAndScansInsideOneObjectLookup`, `testEdgeCoordinatorDowngradeSettlesOnlyWithdrawnCompletions`, `testEdgeCoordinatorObjectDrainSettlesEveryExactRoute`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 229, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
