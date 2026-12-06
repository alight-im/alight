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

        DocText("Evidence for waiters and jetsam").docHeading(1).tocID("evidence")

        DocText(#"""
        A sleepable allocation waits on a reclamation ticket, not on a timeout. The pressure thread answers that ticket only after the pass freed memory, or with honest exhaustion evidence when nothing could be freed. Non-sleepable allocation never waits and never performs sleeping pressure-thread operations. This separation prevents memory pressure from turning every kernel allocation into a locking inversion.
        """#)

        DocText(#"""
        Jetsam is the last rung of the same measurement. It is justified only after pressure policy has signaled processes, reclamation has been attempted in order and free memory remains critical. The victim index orders processes by band and footprint without scanning process history on every change; system-critical processes are never victims. Every termination is recorded in the bounded jetsam-event ledger before it is treated as policy evidence, including termination for the device footprint limit.
        """#)

        DocText("Scale boundaries").docHeading(1).tocID("scale")

        DocText(#"""
        No part of a pressure pass scans arbitrary process, object or compressed-pool history. Changed processes enter a detached chain; victim selection uses fixed band trees; recompression uses the object and compressed-age indexes; victim shards come from the compressed pool's utilization index; allocation tickets use generations and counters. Work that cannot finish in the fixed quantum leaves explicit continuation state so the next pass resumes it instead of either holding memory serialization for unbounded time or forgetting the work.
        """#)
    }
}
