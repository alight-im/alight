import DocKit

/// Conceptual contract for epoch-protected publication cells: writer
/// serialization, scoped reads, exact predecessor retirement and the reason
/// publication and reclamation are separate synchronization edges.
@DocPage(title: "Tarwin epoch publication", path: "tarwin/sync/epoch-publication")
enum EpochPublicationDocumentation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Section 15.1's epoch primitive is often described as deferred reclamation, but deferred reclamation is only the safe half of a larger protocol. A read-mostly table or object owner also has to replace one visible representation with another without letting readers tear the replacement, without reclaiming storage still reachable through the new representation and without losing the predecessor when writers race. `KernelEpochPublication` is that publication half for one word-sized cell.
        """#)

        DocText(#"""
        The word is representation, not ownership by itself. It can be the address bits of immutable object storage, a fixed table index with a generation, or another word-sized capability encoding chosen by the composition. Zero is reserved as the empty value. Nonzero storage must already be initialized before publication; the cell's release store is the publication edge, while the reader's acquire load happens inside the epoch domain of the reclaimer that will eventually retire replaced storage.
        """#)

        DocText("Read scope is the lifetime boundary").docHeading(1).tocID("read-scope")

        DocText(#"""
        A reader enters through `withRead(in:slot:)`, receives the word inside that scope and may use the named storage only while the scope remains active. Leaving the scope does not erase a copied word as evidence, but it ends any right to dereference or otherwise depend on the storage it names. `diagnosticValue` is deliberately separate: it is useful for tests, deadlock evidence and machine inspection, but it is not a pin and must never be treated as one.
        """#)

        DocText(#"""
        This shape matters because epoch safety is not a property of one atomic load. A reader that enters after a replacement may see only the new word. A reader already inside may still hold the old word. Both are correct. The reclaimer's grace-period machinery is what keeps the old storage alive until every participant that could still hold it has left.
        """#)

        DocText("Writers replace exactly one predecessor").docHeading(1).tocID("writer-edge")

        DocText(#"""
        Writers serialize on the cell's fixed gate. While that gate is held, unconditional publication and conditional publication inspect the same current word that the mutation will replace. Conditional publication therefore answers a real serialized expectation: `.notCurrent` carries the exact word found by that writer edge, not a later unlocked sample. This is the form a removal or update path uses when it has already observed a value inside an epoch and must refuse publication if another writer won first.
        """#)

        DocText(#"""
        Publishing the same word is `.unchanged`. It is not a convenient way to requeue storage for reclamation, because that storage is still reachable by every new reader. If the predecessor is nonzero, the writer must supply the intrusive retirement node embedded in exactly that predecessor. If it cannot, publication fails before mutation as `.retirementUnavailable`. There is no state in which the new word is visible while the old word's reclamation ownership is ambiguous.
        """#)

        DocText(#"""
        After the release publication, the old word is unreachable to new readers. Its node is then queued with the epoch reclaimer after the writer gate is released. That ordering cannot free storage early: the grace period begins only when retirement is queued, and retirement necessarily happens after the replacement edge. Keeping reclaimer insertion outside the writer gate also avoids inventing a nested lock-order edge between writer serialization and reclaimer chain mutation.
        """#)

        DocText("Scale and interrupt behavior").docHeading(1).tocID("scale-interrupts")

        DocText(#"""
        Publication is constant-time in the population being represented. It does not scan the table, object graph or retirement backlog: one serialized word is replaced and at most one predecessor node is appended intrusively. Reclaimer backlog is explicit backpressure evidence through `EpochReclaimer.report`; it never changes the publication protocol. The turnover benchmark exists to catch accidental dependence on backlog or node population.
        """#)

        DocText(#"""
        Interrupt-safe forms use the caller's architecture mask around the writer-gate edge and again around the independent reclaimer insertion edge. They do not mask readers, because readers never take the writer gate. Nor do they make it safe to run arbitrary payload destruction in interrupt context: destruction remains the reclaimer handback owner's responsibility after `advance` returns the node.
        """#)

        DocText("Composition obligations").docHeading(1).tocID("composition")

        DocText(#"""
        A composition must use one reclaimer consistently for one publication cell. The primitive receives the reclaimer on each operation rather than owning a reference to the noncopyable reclaimer, so the normal composition is to place both under one owner. The retirement-node lookup runs inside the writer gate and must be bounded, non-sleeping, non-faulting and non-allocating. It must map only the exact predecessor to live embedded node storage; inventing a node, reusing one already owned by the reclaimer or returning another object's link violates the ownership contract.
        """#)

        DocText(#"""
        `KernelEpochPublication` does not make multiword updates atomic. It publishes one word. A table that needs multi-entry consistency must either make that word name immutable versioned storage or compose a higher-level generation or sequence protocol. Epochs protect lifetime; they do not replace transactional shape.
        """#)
    }
}
