import DocKit

/// Conceptual contract for Tarwin's epoch reclamation machinery: per-CPU
/// reader slots, bank flips, grace-period tickets, intrusive retirement
/// chains and bounded handback quanta.
@DocPage(title: "Tarwin epoch reclamation", path: "tarwin/sync/epoch-reclamation")
enum EpochReclamationDocumentation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Section 15.1's epoch primitive solves a lifetime problem, not a visibility problem. A reader of a read-mostly table must be able to reach storage without taking a lock, while a writer that has made that storage unreachable to new readers must eventually recover it. The unsafe interval is the overlap: readers that entered before the replacement may still hold the old storage. `EpochDomain` and `EpochReclaimer` close that interval without ever blocking a reader, scanning a chain on the hot path or allocating a node.
        """#)

        DocText(#"""
        The publication half of the protocol — how one word is replaced so that the predecessor becomes unreachable exactly once — is the publication cell's contract and is documented separately. This page is about what happens after: how retirement is queued, how the machine proves every reader that could still see the batch has left, and how storage is handed back in bounded quanta.
        """#)

        DocText("Reader slots scale with CPUs, not with reads").docHeading(1).tocID("reader-slots")

        DocText(#"""
        Every CPU that may enter an epoch owns one padded `EpochReaderSlot` in caller-pinned storage. A read entry increments one counter in the slot of the CPU it entered on and the matching exit decrements it, so two CPUs resolving handles never write the same cache line and a read costs the same on one CPU as on thousands. The slot index only spreads contention: a reader that is preempted, migrated or interrupted by a nested reader on the same slot remains exact, because the counters are atomic and because entry and exit always pair on the slot that was entered.
        """#)

        DocText(#"""
        The domain alternates between two reader banks, even and odd. Entry samples the current bank, increments that bank's counter and rechecks that the bank is still current before the body runs; a flip that raced the increment is detected and the entry retries against the new bank. This is why a reader never takes a lock and why the flip side can reason exactly: once the bank flips, no new reader can join the old bank, and the old bank drains as existing readers leave.
        """#)

        DocText("One grace period at a time").docHeading(1).tocID("grace-periods")

        DocText(#"""
        Retirement is evidence that a node is already unreachable to new readers; it is never the cause of unreachability. Nodes retired since the last bank flip accumulate in the pending chain. When a writer or reclaimer owner starts a grace period, the pending chain becomes the in-flight batch, the domain flips its reader bank and the batch's ticket names that flip. The batch is safe exactly when every slot's counter for the old bank is zero. One grace period is in flight at a time, so a reader that never leaves holds back its batch and every later one — an exact, visible backpressure condition rather than hidden memory growth.
        """#)

        DocText(#"""
        `inspectLag` names the participant slots still pinning the in-flight ticket. The scan rechecks the ticket after visiting every slot, so an active answer is known not to have raced completion; a completion that won concurrently is reported as inactive rather than as a half-valid mixture of reader evidence. This diagnostic takes no gate and costs one bounded pass over the fixed slots, never a scan of retired storage.
        """#)

        DocText("Intrusive chains and bounded handback").docHeading(1).tocID("chains-handback")

        DocText(#"""
        Retired nodes move through three intrusive FIFO chains — pending, grace and ready — linked through storage the owner embeds in the retired object. The reclaimer never interprets the storage around the link, allocates nothing and never copies a node. `retire` is one constant-time append under a spin gate; `retireBatch` links a caller-staged batch while it is still private and splices it with the same single gate acquisition, so replacing a whole table does not pay one gate round trip per node. Interrupt-safe forms mask exactly the append edge, because entering the gate unmasked on a CPU whose interrupted victim holds it would spin forever.
        """#)

        DocText(#"""
        `advance` moves the machine in bounded quanta: it finishes an in-flight batch whose readers have left, starts the next batch's grace period and hands back at most the caller-selected number of ready nodes. Handback is the moment ownership returns to the reclaimer's owner for destruction; nothing is freed early because a node reaches the ready chain only after its grace period completed. The bound is deliberate: destruction cost is proportional to the caller's quantum, never to backlog or machine history, and a writer can use `report`'s consistent three-chain accounting as backpressure evidence without scanning anything.
        """#)

        DocText("Composition obligations").docHeading(1).tocID("composition")

        DocText(#"""
        One reclaimer owns one domain, and a composition places them under one owner so the coupling is structural. Every access to storage that can be retired happens inside `withRead` on the accessing CPU's slot, including nested or interrupted access. Retirement nodes must be distinct, live, embedded in exactly the storage being retired and exclusively transferrable; a node the reclaimer already owns must never be retired again. The owner recovers its container from a handed-back node address — the reclaimer itself knows nothing about the objects it carries.
        """#)

        DocText(#"""
        The validation evidence for this machinery is behavioral: readers inside an epoch pin the batch they could see, a reader that never leaves holds back exactly its batch and the later ones, batch retirement preserves buffer order as FIFO chain order, the interrupt forms take exactly one mask token around the append edge, hostile interleavings agree with an independent single-threaded model and the turnover benchmark proves retirement and advancement costs stay constant as thousands of nodes recycle through fixed-size batches.
        """#)
    }
}
