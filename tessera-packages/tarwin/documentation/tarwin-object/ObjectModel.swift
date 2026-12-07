import DocKit

/// Conceptual documentation of the Tarwin object model: what a kernel object
/// is, how identity, signals, observers and in-flight operations behave over
/// the object lifetime, and which package machinery implements each rule.
///
/// This is the subsystem page for `tessera-packages/tarwin/tarwin-object`,
/// covering Tarwin specification section 9.1 and the observer rules of
/// section 9.6. It is conceptual documentation, not the evidence ledger: the
/// requirement-by-requirement status lives in the coverage ledger and the
/// mechanism choices in the decision ledger.
@DocPage(title: "Tarwin objects, signals and lifetime", path: "tarwin/object-model")
enum ObjectModel {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Everything a Tarwin handle can name is a kernel object: a fixed-size header plus the type-specific state the object kind requires. The header carries the object's identity (koid), its owning job, its kind, its maximum rights, its reference counts and its signal word. Object memory is caller-pinned fixed storage: the kernel never allocates hidden memory for an object, and an object's storage cost is charged to the job on whose behalf it exists.
        """#)

        DocText("Identity").docHeading(1).tocID("identity")

        DocText(#"""
        A kernel object identifier is never reused within a boot. One kernel-instantiated KoidSource issues monotonically increasing 64-bit identifiers and fails closed at exhaustion rather than recycling a value. Because identity is never repeated, a stale ticket, handle or registry slot can never accidentally name a younger object that happens to occupy recycled storage: exactness of identity is what makes every cancellation and destruction edge in the object package exact rather than heuristic.
        """#)

        DocText(#"""
        Object kind numbering is centralized and machine-checked: kind zero is the defined absence of an object, kinds 1 through 16 follow the LibTessera object table, codes 17 and 18 are reserved and unallocatable, and Tarwin-private kinds such as the fence occupy the upper range exactly as the added-object table of the specification states. The behavioral coverage population is the full current numbering boundary, not only the implemented prefix: it probes every Tessera-reserved code through 255 and the first future-backend code, requiring each unimplemented number to fail closed rather than merely omitting it from evidence. Presence objects never carry the Duplicate or Transfer right, and that ceiling is enforced before identity is issued so no presence capability can ever exist in a transferrable form.
        """#)

        DocText("References and destruction").docHeading(1).tocID("references")

        DocText(#"""
        Two counts govern the object lifetime. The object reference count keeps the object alive; only the final releaser wins the exactly-once destruction transition. The handle reference count tracks closeable capability handles wherever they reside, including in transit through the kernel, and its one-to-zero transition is where job kill-on-close policy fires. The two counts are deliberately separate: kernel references and borrowed non-closeable names must never trigger user-visible close policy, and object destruction must never be gated on userspace close behavior.
        """#)

        DocText(#"""
        Destruction is one terminal edge with a fixed order, composed by ObjectLifetime.destroy. In-flight operations complete Cancelled in registration order first, then observers drain in arming order. Operations come first because the Cancelled completion is the object's answer to work it admitted, the primary terminal rule of the specification; observer draining is the terminal edge of the object's signal state, which no longer exists once the object is gone. The order across the two halves is arbitrary where the specification is silent and is pinned by decision OL-001 so every composition produces identical, deterministic shutdown evidence. A repeating or edge observer whose completion is still in flight is identified as such in the destruction evidence: the queued completion owns that wait's terminal reporting path, and no second terminal packet may be synthesized for it.
        """#)

        DocText(#"""
        Object memory accounting is part of the same lifetime rather than a parallel allocator note. ObjectLifetime.createAccountedHeader first resolves the header's owning job through the job tree's koid index, then charges the complete fixed memory footprint — the object header plus the type-specific memory whose lifetime is exactly the object's — atomically across the job ancestry. Only after that charge exists does construction validate the kind and rights and issue a never-reused koid; construction refusal rolls the charge back before returning. The successful header immutably carries the charged byte count, so a destruction path cannot pair the object with a different size supplied later. Reclamation is deliberately separate from final reference release: the winner still drains operations, observers and type-specific state first, and ObjectLifetime.reclaimMemory runs only when the storage really leaves the object population. That edge requires the final-release transition, resolves the still-registered owner job and uses an atomic header guard to reverse exactly the carried bytes exactly once. A killed job therefore remains non-empty until every object it owns is reclaimed, while live-object and duplicate-reclamation attempts are lifecycle or corruption evidence rather than silent success.
        """#)

        DocText(#"""
        The rights-aware production form keeps that same order while also settling revocation routes. ObjectRevocationObjectSpace is only a fixed directory from an object's immutable koid to the operation and observer state its kind owner already pinned; it does not own object storage and does not introduce a second object lifetime. ObjectRevocationSpaceLifecycle joins the two edges that are easy to separate incorrectly: creation registers the initialized object before a handle can name it, and releaseAndDestroyObject lets only the unique final-reference winner enter the koid-selected shard gate, exact object lock, operation drain, observer drain and unregistration edge. A nonfinal release is one atomic word and pays no directory cost. Every terminal rights surface derives the object identity from the immutable header in hand rather than accepting a parallel koid, so a composition cannot settle one object's work against another object's routes.
        """#)

        DocText("Signals and observers").docHeading(1).tocID("signals")

        DocText(#"""
        Every object carries a 32-bit signal word. The object layer owns two separate halves of that contract. TarwinObjectSignals is the centralized LibTessera vocabulary: bits 0 through 15 are defined per exact object kind, bits 16 through 23 are reserved, and user bits 24 through 31 exist only on Event and EventPair. The model also carries the cross-sectional bits the compact table omits or does not own: Timer, Fence and Interrupt use SIGNALED, Watch includes OVERRUN, and WakeLock uses PEER_CLOSED for policy revocation. Kinds absent from the specification's signal table and cross-sectional rules have an empty vocabulary rather than a permissive one. The ObjectLifetime arming edge applies that vocabulary before an observer occupies capacity, so a foreign or reserved bit is InvalidArgument evidence rather than a permanently dormant observer. Behavioral coverage therefore probes all 32 signal rows: for each defined bit it proves both delivery through one kind that defines it and refusal through one kind that does not, while presently unassigned low bits 7 through 15 and architecturally reserved bits 16 through 23 must be refused before publication. Publication and observation remain kind-independent machinery: observers are object-owned intrusive slots in arming order, and signal publication is a single edge in which the word update and the arming-order observer delivery happen together under the object lock.
        """#)

        DocText(#"""
        Three wait modes exist, matching the LibTessera WaitOptions vocabulary. A once wait is level-triggered and completes at most once. A repeating wait is level-triggered with consumption-gated re-evaluation: at most one completion is ever in flight, and the observer is evaluated again only when the port reports the last completion taken and the level still is asserted. An edge wait snapshots the armed intersection and reports only rising bits, with the same consumption gate: while one edge completion is in flight, subsequent rises accumulate as pending event evidence rather than independent packets, and taking the completion publishes exactly their union. The consumption gate is what makes both multi-shot modes safe: neither a level that stays asserted nor a rapidly toggling edge source can produce an unbounded synchronous completion stream, because rearming is impossible until userspace has taken the previous completion.
        """#)

        DocText(#"""
        Correctness of arming depends on evaluating the wait against the signal word current under the object lock at the instant of arming. The ObjectLifetime composition edges read the live word inside the edge rather than accepting a caller-sampled word, which makes the correct evaluation the only possible evaluation: a composition cannot read the word outside the lock or before an intervening publication and then arm against the stale sample.
        """#)

        DocText("In-flight operations").docHeading(1).tocID("operations")

        DocText(#"""
        Asynchronous operations admitted against an object are registered in the object-owned operation set at admission. The registry records the exact handle namespace owner (the never-reused koid of the process whose table admitted the operation), the handle name, the completion key and the opaque destination port as kernel-owned descriptions, never as user-supplied authority. Registration is constant-time and independent of both capacity and population; free slots are intrusive chains and arming order is a doubly linked list.
        """#)

        DocText(#"""
        Terminal publication is part of the state transition: the completion is posted while the object lock is still held and before the operation is unlinked, so destruction cannot interleave and turn an already-selected normal completion into a Cancelled one or the reverse. Every operation reaches exactly one terminal outcome. Explicit cancellation, exact handle-close cancellation and destruction cancellation are the same single terminal transition; a stale ticket can never terminate a later use of the same fixed slot because slots carry generationed serials.
        """#)

        DocText("Diagnostic names").docHeading(1).tocID("names")

        DocText(#"""
        An object may carry a diagnostic name of at most 64 bytes. Names are evidence, not authority, and they are exact UTF-8 rather than arbitrary bytes. The object header owns the last fail-closed validation boundary, rejecting overlong forms, surrogate halves, values above U+10FFFF, truncated sequences and overlength inputs without changing the prior publication; call providers may validate earlier, but no object-kind path can accidentally publish malformed text by bypassing that provider. Names are published through two fixed buffers selected by one atomic publication word that also carries the exact length and a publication generation. A reader never waits behind a writer interrupted mid-update: it snapshots the last complete publication, validates the generation and retries only when another publication has already completed. This keeps reader progress independent of writer interruption, which matters because object headers are any-context and a diagnostic read must never become a blocking point in kernel execution.
        """#)
    }
}
