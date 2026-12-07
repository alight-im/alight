import DocKit

/// Conceptual contract of Tarwin's measured memory-pressure pass: pass-count
/// aging, ordered reclamation, bounded maintenance and the exact evidence that
/// may wake sleepable allocations or justify jetsam.
@DocPage(title: "Tarwin reclaim pressure passes", path: "tarwin/memory/reclaim-pressure")
enum TarwinMemoryReclaimPressureGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Memory pressure is not a timer callback and jetsam is not a substitute for reclamation. A Tarwin pressure pass is a serialized measurement of free memory and of the work the memory system can still do. The pass first applies changed process evidence, then ages memory when its pass-count clock opens an epoch, runs the ordered reclaim ladder, continues bounded background maintenance, answers allocation tickets only with evidence and escalates to jetsam only when the means of producing memory have been honestly exhausted.
        """#)

        DocText("The pass-count aging clock").docHeading(1).tocID("aging-clock")

        DocText(#"""
        Compressed-memory aging is counted in pressure-thread passes rather than seconds. The first pass opens an epoch. Thereafter free memory at or below the critical watermark ages on every pass, memory below the warning watermark ages every second pass and relaxed memory ages every fourth pass. Counting passes is deliberate: the pressure thread already runs more often as memory becomes scarce, so a time-based clock would multiply the same urgency twice.
        """#)

        DocText(#"""
        The clock carries elapsed passes across watermark transitions. Crossing into a more urgent band can open an epoch immediately; relaxing does not discard the passes already counted. This keeps a machine hovering at a watermark boundary from either delaying critical aging behind a stale idle countdown or doubling halvings when the boundary is crossed back.
        """#)

        DocText(#"""
        Production kernel composition publishes the machine's free-page reclaim watermarks to `KernelMemoryPressure`. The pressure thread then advances the clock before the availability snapshot and reclaim work of that pass, so newly cooled pages are compression candidates in the same pass rather than one pass late. An explicit aging notice remains distinct from every other explicit notice. When one arrives in a pass whose clock has already opened an epoch it names that same physical epoch, so manual compatibility pressure cannot accumulate forever behind a permanently critical clock.
        """#)

        DocText("Ordering inside one pass").docHeading(1).tocID("pass-ordering")

        DocText(#"""
        Aging runs before availability is measured. The reclaim ladder then orders volatile purge, clean-file eviction, anonymous compression and compressed swap. These are not independent preferences: they are the specification's cost order. A pass does not swap a compressed block while a cheaper volatile purge or clean eviction remains untried, and underproduction is inherited by later rungs only within the same serialized measurement.
        """#)

        DocText(#"""
        Recompression and victim-shard evacuation are maintenance, not substitutes for reclaim. Recompression shrinks cold LZ4 blocks in place with zstd and has priority because it reduces compressed storage without changing backing identity. Evacuation receives only the operations left in the same bounded maintenance quantum. Moving a block preserves its compressed identity, so object owners and published translations do not change. A conversion failure, transfer edge or unfinished recompression quantum suppresses evacuation rather than hiding the invariant failure behind movement.
        """#)

        DocText("Directed execution of the rungs").docHeading(1).tocID("directed-rungs")

        DocText(#"""
        The measured pass is not a policy sketch beside the memory owner: `executeVirtPressurePass` joins the reclamation skeleton to the real object space, compressed-pool directory, swap ledger and fault director in one serialized pass. Availability comes from the incremental volatile-class, clean-file, compression-candidate and compressed-age cardinalities. Volatile purge is reported as means evidence rather than a dishonest exact page count because volatile discard is object-granular and pin or seal state is per page; selecting its means is still constant-time because the object space maintains the exact volatile list head. The planner caps the rung by the pass goal exactly as it caps the exact cardinalities.
        """#)

        DocText(#"""
        Every rung mutation is revocation-first. Volatile discard, clean-file eviction, compression and swap write-out drain the exact backing's consumers through the fault director's bounded translation quanta before storage ownership changes. Production is counted after the backing transfer edge closes, never merely because a candidate was selected. Volatile overshoot is certified because one object cannot be partly discarded; every other mechanism is clamped to its assignment. This is what makes underproduction inheritance safe: a later rung inherits only deficit honestly left by earlier backing ownership work, never an accounting artifact.
        """#)

        DocText(#"""
        `executeVirtPressureMaintenancePass` unifies that ladder with background maintenance. One physical aging epoch is shared by availability, recompression victim selection and shard-evacuation evidence; continuing a full conversion quantum never ages memory again merely because the fixed budget was spent. Recompression runs after the reclaim deficit has had its bounded chance and before evacuation, and evacuation receives only the remaining operations of the same quantum. The same aging report is therefore evidence for three decisions without three inconsistent snapshots of memory coldness.
        """#)

        DocText("The kernel pressure thread runs the pass, not a mechanism rotation").docHeading(1).tocID("kernel-wiring")

        DocText(#"""
        Production kernel composition wires `KernelMemoryReclaimOwnership` into `KernelMemoryPressure`: the pinned compressed-pool directory, the pass's own aging clock and maintenance continuation, the purge backing scratch and the same fault director the composition's directed faults publish translations through. The production coldness initializer requires that ownership together with the machine watermarks, so a kernel cannot accidentally choose the production aging cadence while silently retaining the compatibility mechanism rotation. Each pressure-thread step then executes one measured pass inside the memory owner's serialization before the pressure service reads free memory, so aging, the ordered ladder and background maintenance share exactly one physical epoch in one step. Because the pass executor mutates compressed pool and object storage directly, exact compressed-pool accounting is republished before that same serialization ends rather than after another memory mutation may already have begun. The service's reclaim port no longer mutates memory at all: it reads the pass's exact outcome evidence, which is the first productive rung in cost order when memory was freed, the first rung still holding candidates when production was blocked rather than absent, or exhaustion exactly when no rung can produce memory. Blocked memory is therefore retried and never escalated past, while a genuinely empty machine reaches jetsam in the same step.
        """#)

        DocText(#"""
        Epoch ownership is exclusive by construction. When the ownership is wired, the legacy pass-count clock and the hand-rolled recompression and evacuation quanta never run beside the pass: there is exactly one aging owner, so memory can never be cooled twice in one epoch or aged after availability was already measured. Explicit aging notices remain consumable compatibility evidence but cannot inject an epoch beside the pass clock. Processor access evidence is collected into the memory owner before the pass begins; a failed collection skips the pass rather than aging hot memory blind, and a skipped pass is never reclamation exhaustion, so jetsam cannot escalate on a collection failure. A composition that publishes watermarks without wiring the pass ownership keeps the legacy mechanism step entire, because half-wiring two aging owners is worse than either one alone.
        """#)

        DocText("Evidence for waiters and jetsam").docHeading(1).tocID("evidence")

        DocText(#"""
        A sleepable allocation waits on a reclamation ticket, not on a timeout. The pressure thread answers that ticket only after the pass freed memory, or with honest exhaustion evidence when nothing could be freed. Non-sleepable allocation never waits and never performs sleeping pressure-thread operations. This separation prevents memory pressure from turning every kernel allocation into a locking inversion.
        """#)

        DocText(#"""
        Jetsam is the last rung of the same measurement. It is justified only after pressure policy has signaled processes, reclamation has been attempted in order and free memory remains critical. The victim index orders processes by band and footprint without scanning process history on every change; system-critical processes are never victims. Every termination is recorded in the bounded jetsam-event ledger before it is treated as policy evidence, including termination for the device footprint limit.
        """#)

        DocText("Scale boundaries").docHeading(1).tocID("scale")

        DocText(#"""
        No part of a pressure pass scans arbitrary process, object or compressed-pool history. Changed processes enter a detached chain; victim selection uses fixed band trees; volatile purge selects and rotates victims through the memory object's intrusive class inside a fixed object quantum; recompression uses the object and compressed-age indexes; victim shards come from the compressed pool's utilization index; allocation tickets use generations and counters. Work that cannot finish in the fixed quantum leaves explicit continuation state so the next pass resumes it instead of either holding memory serialization for unbounded time or forgetting the work.
        """#)
    }
}
