import DocKit

/// Conceptual documentation of Tarwin revocation: how close, rights reduction
/// and transfer propagate to the exact operations admitted through a
/// capability, and how the routing machinery keeps that propagation
/// independent of object population.
///
/// This is the subsystem page for `tessera-packages/tarwin/tarwin-object`'s
/// revocation half (the `revoke` nested package), covering Tarwin
/// specification section 9.3 with the LibTessera handle-close rules.
@DocPage(title: "Tarwin revocation and exact cancellation", path: "tarwin/object-revocation")
enum Revocation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Revocation is the exact cancellation of in-flight operations when the capability they were admitted through ceases to authorize them. Tarwin revocation is never a scan and never a broadcast: every revocation edge finds exactly the operations it must cancel, at cost independent of the object population, the process population and the handle-table capacity. Three edges propagate differently because they mean different things, and confusing them is the classic capability-system bug this machinery exists to prevent.
        """#)

        DocText("The three edges").docHeading(1).tocID("edges")

        DocText(#"""
        Close is all-or-nothing for the exact process and handle pair: every operation admitted through that pair completes Cancelled, while operations admitted through a duplicate handle or through the same numeric handle in another process are undisturbed. Close invalidates before the handle reference is dropped, so no admission can slip between the revocation and the capability's death.
        """#)

        DocText(#"""
        Rights reduction revokes by intersection: only operations whose admitted rights intersect the rights being withdrawn are cancelled. An operation that needed none of the withdrawn rights continues to its own terminal completion. Replacement keeps the capability live — it is a downgrade of the same capability, not close-plus-create — so the route survives and each rights-cancelled completion is settled exactly once.
        """#)

        DocText(#"""
        Transfer is not close. Moving a handle to another process withdraws the local name for future admissions but does not cancel operations already admitted: their completion ownership survives the move exactly as admitted. A successful kernel move reports the transfer exactly once after the table removes the name; a refused move leaves both the capability and its revocation evidence untouched.
        """#)

        DocText("Routing").docHeading(1).tocID("routing")

        DocText(#"""
        Exact cancellation without scanning is possible because admission is recorded. The revocation router is a fixed index that records, for each exact process/handle edge, the owning object's koid and the number of operations admitted through it. Admission is reserve-publish-or-roll-back: an operation that cannot be recorded is never admitted. Close performs a read-only route lookup before waiting for the object operation lock, withdraws the route inside that lock, and scans exactly the owning object once; the router shard lock is released before the object lock is acquired and retaken only for bounded route mutation inside it, so lock ordering never inverts.
        """#)

        DocText(#"""
        Inside the object, the operation registry chains every in-flight operation under the exact process/handle pair that admitted it through an intrusive hash structure, so the close lane touches exactly the matching operations in registration order. Destruction of the object settles every drained operation by the exact pair it used, which keeps the router's counts exact even when the object dies before its handles.
        """#)

        DocText("Linearization").docHeading(1).tocID("linearization")

        DocText(#"""
        The admission/close race is linearized by exact-name revalidation under the object operation lock immediately before publication: the operation is registered only if the capability still exists and still authorizes it at that instant. An operation admitted before the close edge is cancelled by it; an operation admitted after it was never authorized. There is no window in which an operation is neither cancelled nor validly admitted, and no operation completes twice because the terminal transition is the single exactly-once edge that unlinks it.
        """#)

        DocText("Composition").docHeading(1).tocID("composition")

        DocText(#"""
        The revocation package supplies the machinery as fixed-capacity caller-pinned primitives and composition coordinators: the revoking handle table wraps table mutation with route propagation, and the edge coordinator joins the router and the per-object operation sets in the required lock order. ObjectRightsLifetime is the complete per-object composition surface. It reserves and publishes admission as one transaction, makes normal completion and explicit cancellation retire the generationed operation ticket and its exact route in the same object-lock edge, propagates close and replacement downgrade, and implements destruction in the fixed cross-half order: operations complete object-destroyed in registration order with route settlement first, then observers drain in arming order with in-flight repeating completions identified rather than duplicated. Kernel object spaces compose this surface rather than re-pairing router and registry edges by hand, because the exactness invariants — generationed tickets, exactly-once terminal publication, exactly-once route settlement and population-independent cost — are the properties every object kind must share.
        """#)
    }
}
