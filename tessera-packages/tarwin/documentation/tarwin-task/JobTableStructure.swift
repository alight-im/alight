import DocKit

/// Conceptual documentation for the fixed-capacity job table's storage and
/// indexing structure: treap lookup, intrusive ancestry, the free chain and
/// the destruction rule that keeps the tree exact without allocation.
@DocPage(title: "Job table structure", path: "tarwin/task/job-table-structure")
enum JobTableStructureGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        `JobTable` is the kernel's fixed-capacity owner of the job tree section 11.1 describes: one tree rooted at the kernel's root job, every job carrying the policy its children inherit as ceilings. Section 11.1 makes lookup, admission, accounting, freezing and closure kernel hot paths but says nothing about representation, and the representation is where Tarwin's population-independent cost rule is won or lost. Scanning fixed capacity would make every operation grow with unrelated jobs and with slots that have never been used, so the table instead carries three intrusive indexes inside each fixed slot and never allocates.
        """#)

        DocText("Three intrusive indexes in one fixed slot").docHeading(1).tocID("three-intrusive-indexes-in-one-fixed-slot")

        DocText(#"""
        Every slot simultaneously participates in three structures. The job-id treap indexes live jobs by identifier, using a mixed value of the kernel-issued id as the heap priority. Because job identifiers are issued once per boot and never reused, the mixed priority is effectively random per key, giving expected-logarithmic lookup without allocation, recursion or rebalancing state beyond the links the slot already has. The first-child/next-sibling tree is the ownership structure itself: ancestry walks follow parent links, and subtree iteration touches only the live child tree. The free chain consumes unused slots in constant time. All of the links live inside the fixed slot, so inserting or removing a job never allocates, and destroying one unlinks all three indexes before the slot can be reused.
        """#)

        DocText(#"""
        The treap's shape is maintenance evidence rather than a correctness dependency. Lookup, admission and accounting walk only the nodes their operation genuinely concerns: a lookup descends the treap, a policy validation walks the live ancestry, a subtree walk visits the live child tree. None of them is proportional to table capacity or to the count of jobs the operation is not about. This is what makes inherited ceilings enforceable at scale: because every admission and charge walks every ancestor anyway, two windows or resource kinds can stay incomparable encodings and still compose into one exact ceiling decision.
        """#)

        DocText("Recursive totals are maintained, never scanned").docHeading(1).tocID("recursive-totals-are-maintained-never-scanned")

        DocText(#"""
        Everything a job reports about its subtree is aggregate state updated on the edge that changes it. Process population is recursive because it enforces the inherited population ceiling and decides when terminal death is vacant, while the direct-membership count object information exposes is maintained separately on attach and detach so the two facts can never be confused. Child-job counts are maintained at link and unlink time. Memory is one combined recursive total — process footprint and kernel-object memory consume the same job ceiling — plus a kind-specific kernel-memory total so an object release can never debit process footprint merely because the combined number is large enough. Producing a `JobInfo` snapshot therefore reads fixed slots; it does not walk the sibling chain or descend the subtree.
        """#)

        DocText(#"""
        CPU is two accumulators with different truths. The windowed accumulator is throttle evidence and rolls when its measuring window ends; the monotonic total never rolls and is the value object information and termination diagnostics consume. In-flight scheduler admissions hold a third quantity, reserved budget, which is ownership rather than consumption: it enforces the ceiling before execution and is replaced by exact consumed nanoseconds, or released, only at the settlement edge. Because reservations occupy remaining capacity immediately, simultaneous admissions on independent CPUs cannot spend the same window budget twice.
        """#)

        DocText("Destruction is restricted to exact empty leaves").docHeading(1).tocID("destruction-is-restricted-to-exact-empty-leaves")

        DocText(#"""
        A job object can outlive its usefulness but not its obligations. Destruction is permitted only for an empty leaf: no handles, no memory or realtime charge, no child jobs and no processes beneath it. The restriction preserves the tree's ownership invariants — an ancestor's recursive totals are exact precisely because no member can vanish beneath it while still owning resources — while preventing retired jobs from consuming table capacity forever. When destruction does happen it unlinks the treap, the sibling chain and the free-chain membership in one edge, so no index can observe a half-destroyed slot.
        """#)

        DocText("Death publication is separate from destruction").docHeading(1).tocID("death-publication-is-separate-from-destruction")

        DocText(#"""
        A killed job whose subtree population reaches zero is vacant, but vacancy is not instant object death. The exact-once death transition links the fixed slot into a FIFO publication chain guarded by a pending bit, so repeated removals and repeated kills cannot enqueue a second transition. `pendingDeadJobCount` is constant-time worker evidence maintained on the queue edges themselves, never a scan of job capacity. The object-signal edge drains the chain in order, and only then is the slot free for destruction. This separation is what lets a fixed job slot survive beneath an in-flight signal without tombstones: the slot itself is the transition's ownership storage.
        """#)

        DocText("Scale boundary").docHeading(1).tocID("scale-boundary")

        DocText(#"""
        Treap lookup is expected-logarithmic in live job population; ancestry validation is proportional to depth because depth is exactly the authority being validated, with scale evidence at a 1,024-deep chain; creation, destruction, freeze membership and death publication are constant or subtree-proportional work. Nothing the table does is proportional to the capacity it was pinned with or to population it is not acting on. The freeze controller reuses the same structure for its own resident thread slots — a mixed-identifier treap for threads, an intrusive free chain, and exact job grouping of threads committed to their user-return stop — so freeze, thaw and every kernel exit boundary stay population-independent under the same rule.
        """#)
    }
}
