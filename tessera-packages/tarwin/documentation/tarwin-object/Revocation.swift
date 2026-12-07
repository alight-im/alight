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
        Close is all-or-nothing for the exact process and handle pair: every operation admitted through that pair completes Cancelled, while operations admitted through a duplicate handle or through the same numeric handle in another process are undisturbed. Close invalidates before the handle reference is dropped, so no admission can slip between the revocation and the capability's death. Handle.closeMany is only iteration of that same edge over an immutable kernel-private input copy: list order is observable, an invalid entry never stops later entries, and each valid close still propagates before its object reference is dropped. The revoking table composes the shared batch edge rather than maintaining a second close loop, so single close, batch close and process-exit drain cannot drift into different cancellation semantics.
        """#)

        DocText(#"""
        Rights reduction revokes by intersection: only operations whose admitted rights intersect the rights being withdrawn are cancelled. An operation that needed none of the withdrawn rights continues to its own terminal completion. Replacement keeps the capability live — it is a downgrade of the same capability, not close-plus-create — so cancelled operations settle the old route individually, while every surviving operation and wait migrates its exact owner/handle metadata to the replacement and their route population moves beneath the same object-lock edge. If an admission through the replacement wins that race, the two generations merge because they are one logical capability; closing the replacement then cancels both populations exactly once.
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

        DocText("Asynchronous waits").docHeading(1).tocID("async-waits")

        DocText(#"""
        An Object.waitAsync observer is itself an operation in flight through the capability that armed it, for the whole time the observer remains armed. Userspace-admitted observers therefore carry the exact process and handle identity in the object-owned observer slot, and rights-aware admission reserves the same exact revocation route used by every other in-flight operation. Closing that capability drains those waits in arming order and hands their opaque completion destinations back to the cancellation path; a duplicate handle to the same object, the same numeric handle in another process and kernel-owned internal observers all remain live. Because every waitAsync admission requires Wait, replacement revocation cancels those waits exactly when the withdrawn rights intersect Wait and leaves them armed when they do not. Those survivors migrate to the replacement handle rather than remaining unreachable behind the invalidated generation. The observer set uses fixed per-object handle buckets for that lookup, so exact cancellation does not scan unrelated objects or collapse all waits on one object into a shared fate. If a repeating wait already has one completion in flight, that queued completion remains the terminal-reporting owner and close must not synthesize a second terminal packet for the same operation.

        ObjectRightsLifetime.waitAsync is the complete admission edge rather than an example of wiring two registries together. It first uses the generic object-call plane to prove the exact published handle, Wait right and kind-specific signal vocabulary beneath the handle-table read epoch. It then enters the caller's exact-object lock around one internal arming edge, derives the revocation object koid from the pinned object header itself, reserves the exact route and revalidates that the same handle generation is still published before occupying observer capacity. A close that wins before that linearization point therefore yields revoked-before-admission with the route rolled back exactly once; a missing Wait right never enters the object lock at all. The destination port remains an opaque completion token here because its capability pinning belongs to the IPC composition, not to signal observer accounting.
        """#)

        DocText("Synchronous waits").docHeading(1).tocID("sync-waits")

        DocText(#"""
        Object.wait is also an in-flight operation for the whole time its thread is blocked. It is not merely a scheduler sleep: admission depends on Wait authority through the exact handle, close of that handle must cancel it, replacement that withdraws Wait must cancel it, and object destruction must complete it in the same registration order as every other object operation. The revocation layer therefore records blocking waits directly in the object-owned operation registry rather than in a second object population. A nonzero wait mask marks the record as a synchronous wait; zero is not a legal wait mask and remains the exact not-a-wait marker. Timeout and thread interruption are ordinary bounded-wait endings rather than capability cancellation, but they still retire the operation ticket and route exactly once.

        ObjectRightsLifetime.waitBlocking is the complete admission edge for that operation. It consumes the generic handle resolution and nonzero kind-mask validation, enters the exact object lock derived from the pinned object, copies the revocation object koid from that object itself and revalidates the same handle generation before publishing operation metadata. The synchronization layer still owns sleeping, deadlines and thread wakeup; this edge deliberately publishes only the rights-aware in-flight operation evidence. If the signal word is already satisfied at the object-lock linearization point, admission completes immediately and consumes neither a route nor an operation slot.
        """#)

        DocText(#"""
        Signal publication has one deterministic ordering edge: the object signal word is updated, satisfied synchronous waiters complete in operation registration order with the exact satisfying signal intersection copied into terminal evidence, and only then asynchronous observers are delivered in arming order. Because the blocking wait lives in the same operation registry, close, replacement migration or withdrawal, destruction and exact route accounting need no parallel cancellation convention; an intrusive synchronous-wait chain keeps signal publication bounded to that subpopulation rather than ordinary unrelated operations. An already satisfied wait completes at admission and occupies neither an operation slot nor a route; there is no representable instant in which close can cancel a wait that userspace has already completed.
        """#)

        DocText("Wait route lifetime").docHeading(2).tocID("wait-route-lifetime")

        DocText(#"""
        The route lives exactly as long as the wait operation. A terminal one-shot signal delivery settles its route in the signal-publication edge; explicit cancellation, replacement revocation and object destruction do the same in their terminal edges. Repeating and edge-triggered deliveries are not terminal because the observer remains armed. Close is different by design: withdrawing the exact-handle route retires the aggregate operation-plus-wait population atomically, and the object scan must account for exactly that population. Copied owner, handle and terminal evidence travels in every signal posting and observer end because the fixed observer slot may be recycled before the composition finishes accounting the edge.
        """#)
    }
}
