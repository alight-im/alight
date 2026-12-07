import DocKit

/// Conceptual documentation of Tarwin Ring objects: the kernel object that
/// binds object identity and rights to one shared-memory ring pair, the
/// exact Appendix A.4 wire rules and the endpoint responsibilities of the
/// kernel and its userspace peer.
///
/// This is the subsystem page for the Ring half of
/// `tessera-packages/tarwin/tarwin-object`, covering object type 29 of
/// Tarwin specification section 9.2 and the shared-memory wire contract of
/// Appendix A.4.
@DocPage(title: "Tarwin Ring objects", path: "tarwin/object-rings")
enum RingObjects {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A Ring object is the kernel object behind one shared-memory ring pair. The object header supplies what every Tarwin object supplies — never-reused identity, rights ceiling, references, signal state and accounting ownership — while the object-bound ring machinery supplies exactly one validated shared-memory pair and the kernel endpoint of each direction. The memory object that backs the pair remains a separate object: the Ring binds to its pinned shared mapping for the Ring lifetime and never re-resolves, reallocates or secretly aliases it.
        """#)

        DocText("Wire shape").docHeading(1).tocID("wire")

        DocText(#"""
        Appendix A.4 fixes the entire representation. A cache-line-aligned shared mapping starts with the TRNG magic, version one and zero flags, followed by the power-of-two entry count and the 64-byte or 128-byte record stride. Request and completion producer and consumer cursors each live on their own cache lines, as do the producer-idle and consumer-idle flags. Entries begin at byte 4096; completion entries follow request entries contiguously.
        """#)

        DocText(#"""
        Geometry is captured once at attach. The entry count is between 64 and 65,536 and a power of two, the stride is exactly 64 or 128 bytes, and the pinned mapping must contain the complete byte extent. A peer can rewrite the shared header later, but that rewrite is only shared-memory corruption: endpoints never reinterpret it and continue using the captured geometry. A mapping that fails validation is never interpreted as a ring at all.
        """#)

        DocText("Free-running cursors").docHeading(1).tocID("cursors")

        DocText(#"""
        Producer and consumer indices are free-running 32-bit counters, not stored entry offsets. Each transfer increments one cursor by one; wrapping at 2^32 is normal and ends nothing. A cursor is reduced modulo the power-of-two entry count only when selecting an entry. The number of entries in use is the producer index minus the consumer index in wrapping arithmetic and may never exceed the entry count.
        """#)

        DocText(#"""
        Every peer cursor is validated before use. A consumer refuses a producer index that overfills the ring or moves backwards; a producer refuses a consumer index that acknowledges future entries or moves backwards. Violation is terminal for the endpoint rather than a data error, because continuing would make every later interpretation of shared memory ambiguous. This exact wrapping comparison is why a ring can carry unlimited entries over its life even though each cursor is 32 bits.
        """#)

        DocText("Publication and notification").docHeading(1).tocID("publication")

        DocText(#"""
        A producer writes a complete record first and publishes the producer cursor only after it, so the cursor is the single edge that makes the entry visible. A consumer copies a record into private storage before publishing consumption; once the consumer cursor moves, the producer may reuse the slot and no byte needed by the completed operation remains shared. Endpoints therefore never validate or interpret mutable shared operands directly.
        """#)

        DocText(#"""
        Idle flags are the only notification oracle. A side that finds no work or no space publishes its idle flag with the required publish-then-recheck sequence; a side that polls instead declares itself busy and does not publish idleness. A completed transfer reports whether the peer idle flag was set, and only that evidence may become the ring Event signal in the composition. The object ring machinery deliberately exposes the evidence instead of hiding a signal inside the wire operation, because the event object and its rights belong to the protocol owner.
        """#)

        DocText("Object binding and orientation").docHeading(1).tocID("binding")

        DocText(#"""
        KernelRingObject binds a Ring object header to one fresh quiescent pair and owns one endpoint of each ring. The constructor refuses a header of any other object kind, so valid shared memory cannot launder a port, memory object or other capability into type 29. Both kernel endpoints capture the same geometry because they read the same immutable wire header before publication.
        """#)

        DocText(#"""
        Orientation is explicit because ring protocols use the wire differently. A port or service ring uses process-produced requests and kernel-produced completions. A driver ring inverts that responsibility: the kernel produces requests and the driver produces completions. The object-facing API is still simply produce and consume: produce is always the kernel-outgoing record and consume the kernel-incoming record. Subsystems therefore cannot accidentally encode the wrong wire direction or attach two producers to one endpoint.
        """#)

        DocText(#"""
        Creation is one pre-publication edge in caller-pinned storage: validate and publish the fixed wire header, construct the type-29 object header, initialize its pinned object storage and attach both kernel endpoints. Invalid memory or geometry touches neither half, and a later failure rewinds the unpublished wire before returning. This mirrors object construction everywhere else in the package: there is no hidden allocation and no instant at which a composition can observe a ring wire without its object identity or an object header without its endpoints. The accounted creation form charges the header plus the fixed kernel endpoint state to the owning job before identity issuance. It deliberately does not charge the shared ring mapping again: that backing is Memory-object storage with its own owner and lifetime. A memory-ceiling refusal rewinds the still-private wire and leaves the job exactly at its prior accounting, while terminal object storage reclamation reverses the carried fixed charge exactly once.
        """#)

        DocText("Scale and lifetime").docHeading(1).tocID("scale")

        DocText(#"""
        Ring operations are fixed-endpoint operations. They do not scan entries, object populations, mappings or unrelated endpoints; cost is independent of the ring capacity except for the entries a caller itself chooses to transfer. Even initialization publishes only the fixed header and control cache lines because entries have no meaning until a cursor covers them. The largest legal 65,536-entry pair follows the same endpoint path as the smallest legal pair.
        """#)

        DocText(#"""
        Reusing a mapping by resetting its cursors is not a valid lifetime edge. Teardown destroys or unpublishes the Ring object and its endpoints; a later ring over reused storage is a fresh object with fresh endpoints. This is the same never-reinterpret rule as handle generations and koids: protocol peers must never wonder whether an old cursor, idle flag or in-flight record belongs to the younger object.
        """#)
    }
}
