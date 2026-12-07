import DocKit

/// Conceptual contract for correctable and uncorrectable memory errors:
/// evacuation when bytes remain valid, failure when they do not, exact victim
/// termination, permanent retirement and the evidence each layer may consume.
@DocPage(title: "Tarwin memory-error retirement", path: "tarwin/memory/error-retirement")
enum TarwinMemoryErrorRetirementGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Memory errors are ownership events. They are not allocator hints, not page cache corruption to be repaired by rereading bytes and not generic process crashes. The platform memory monitor reports whether a frame's contents remain correctable evidence or have already become uncorrectable failure. Those two cases must use different backing transitions because copying bytes is correct exactly when the bytes are still authoritative and precisely wrong once they are not.
        """#)

        DocText("Correctable errors move backing").docHeading(1).tocID("correctable")

        DocText(#"""
        A correctable error is counted against the affected page. Once its count crosses the platform retirement threshold, an occupied evacuable user RAM frame is evacuated. The memory owner proves exact reverse ownership, rejects pinned device memory, inconsistent ownership and nontransparent physical positions, then revokes processor translations and invalidates device translations before mutating backing. Physical/device backing and reserve memory still owned by a live contiguous object are nontransparent because consumers can depend on placement. Reserve memory whose contiguous owner is gone has no remaining placement contract: copy-on-write clones holding it evacuate transparently like ordinary RAM. Only after revocation does the owner copy page bytes, memory tags and dirty state into a replacement frame and retarget every object owner. Consumers fault back through the replacement; no process is terminated because no logical content was lost.
        """#)

        DocText(#"""
        The old frame is retired, not freed. It leaves resident aging and never re-enters the buddy allocator, a contiguous reserve or a large-page reservation. If retirement would otherwise leave a hidden unusable hole inside a transparent large-page reservation, exactly that reservation is dismantled first. Total usable memory therefore decreases honestly by one frame rather than preserving an accounting fiction.
        """#)

        DocText("Uncorrectable errors fail backing").docHeading(1).tocID("uncorrectable")

        DocText(#"""
        An uncorrectable error cannot be evacuated. Copying the frame would manufacture authoritative bytes from data the machine has already declared invalid, while treating the object entry as demand-zero or rereading file data would turn corruption into silent semantic loss. The object entry instead remains in place as failed backing. Object shape, reverse ownership, shared-window relationships and pin metadata stay exact, but every interpretation of contents fails closed: faults, reads, writes, translation publication, compression, further pinning, commits and memory-tag access cannot reinterpret the hole.
        """#)

        DocText(#"""
        The physical frame still does not return to memory supply. Because nothing has to be copied, even contiguous backing can be retired in place. Reverse frame ownership is validated before mutation: the exact owner list must account for every reference and must not already contain partial failure evidence. Victim ownership edges are enumerated before the first revocation, each backing owner revokes every processor and device consumer, all affected object entries are marked failed and the frame is withdrawn permanently. Repeating the same machine-check report is idempotent evidence of retirement, not a reason to report victims twice.
        """#)

        DocText("Health dispositions have an object-memory consumer").docHeading(1).tocID("dispositions")

        DocText(#"""
        The physical health monitor is part of the scalable buddy inventory. One caller-pinned error record exists for every 64-page leaf, while the leaf itself stays small enough for allocation hot paths to copy. A machine-check or corrected-error report resolves through the buddy set's exact physical-address hash chain, attributes an unaligned report to its whole containing page, updates one saturating per-page count or poison bit and answers a disposition. The work is one indexed leaf lookup however much memory the machine has; it never scans memory, allocations or earlier error history. The monitor does not know memory objects, address spaces or process lifetimes. The kernel memory composition consumes that disposition explicitly. A counted error and a retired free frame are passive evidence; an already poisoned frame must never enter a data-copying evacuation; kernel, mixed or unknown ownership returns to the platform owner for panic. An evacuation disposition invokes the correctable backing move, while a terminate-user-mappings disposition invokes victim collection, revocation, backing failure and termination handoff. The nested result remains exact, so a refusal is never mistaken for permission to retire or reuse the physical frame.
        """#)

        DocText(#"""
        This boundary keeps authority in the right layer. The health monitor never mutates object backing and the memory object space never decides error thresholds or kernel-ownership policy. Platform code supplies both representations of one frame — the object-space frame slot and its physical address — and the memory composition refuses to infer ownership from the faulting instruction's privilege. Passive dispositions cannot accidentally revoke devices, terminate victims or reinterpret user bytes; only the two occupied-user-memory actions enter the backing machine.
        """#)

        DocText("Victims are mappings, not merely live translations").docHeading(1).tocID("victims")

        DocText(#"""
        Section 18.5 terminates the processes mapping the page, not only the processes that happened to hold a translation at that instant. The kernel memory composition therefore walks backing ownership through shared slices and object mappings under the memory lock and collects unique generation-qualified address spaces in caller-owned fixed storage. One process may map the object at many virtual addresses and still receives exactly one termination and one crash report. Holding an object handle without mapping the failed page is not victim evidence.
        """#)

        DocText(#"""
        The victim list must be complete before mutation begins. The composition requires one fixed victim slot per address-space slot and refuses the operation up front if that proof is absent; no partial victim list can become a partial termination policy. Victim collection is proportional to backing ownership and mappings of that backing, with per-address-space pass stamps preventing quadratic deduplication. It never scans process history, object history or every virtual mapping of the machine.
        """#)

        DocText("Termination happens outside the memory lock").docHeading(1).tocID("termination")

        DocText(#"""
        Memory-error termination is a process-lifetime operation and crash reporting can involve task state outside memory management. The memory composition therefore completes victim collection, translation revocation, backing failure and physical retirement under memory serialization, releases that lock and only then invokes the termination handoff once for each generation-qualified victim. The callback receives the physical page as crash evidence. Its implementation, outside the memory package, marks the process `Crashed` and records the section 28.4 report whose cause is `MemoryError` because `ProcessInfo.terminationReason` itself has no memory-error value. A false answer means only that this exact process generation has already exited or begun termination.
        """#)

        DocText("Kernel memory does not degrade into process death").docHeading(1).tocID("kernel-memory")

        DocText(#"""
        The same mechanism must never launder kernel damage. An uncorrectable error in unknown memory or memory owned as kernel data is a kernel panic at the machine-check owner, not a user-object termination path. The memory object's operation refuses free slots, physical or device frame slots and inconsistent reverse ownership. Kernel ownership classification therefore remains a prerequisite at the platform boundary: user-memory retirement is available only after the frame is known to be RAM backing of the memory object space.
        """#)

        DocText("Failure evidence remains honest after the error").docHeading(1).tocID("aftermath")

        DocText(#"""
        After backing failure, stale translations are absent, new faults fail as backing failure and destroyed objects cannot resurrect the frame. A process that maps an already failed object later is not retroactively a victim of the original machine check; its access simply cannot succeed. This distinction prevents both under-reporting and over-reporting: victims are the mappings present when corruption arrived, while later attempts receive ordinary backing-failure evidence rather than fabricated memory or invented crashes.
        """#)
    }
}
