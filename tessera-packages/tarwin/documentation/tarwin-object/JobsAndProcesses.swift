import DocKit

/// Conceptual documentation of Tarwin jobs, processes and threads as the
/// object package implements them: the job tree as the accounting and policy
/// root, process standing and exit edges, thread admission and launch shape,
/// and the scaling rules that keep every operation proportional to the work
/// it performs.
///
/// This is a subsystem page for `tessera-packages/tarwin/tarwin-object`,
/// covering Tarwin specification section 11 (jobs, processes and the
/// process termination order) and the width rules of section 32. It is
/// conceptual documentation: the requirement-by-requirement status lives in
/// the coverage ledger and the mechanism choices in the package decision
/// ledger.
@DocPage(title: "Tarwin jobs, processes and threads", path: "tarwin/object-jobs")
enum JobsAndProcesses {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A job is the unit of accounting, policy and teardown; a process is the unit of execution and handle ownership; a thread is the unit the scheduler runs. The object package implements all three in one composition because their lifetime rules are inseparable: a job policy means nothing until a process stands beneath it, a process means nothing until the job tree accounts for it, and a thread means nothing until a process has admitted it. JobTree is the tree-wide registry of jobs and their member processes; ProcessExecution is one process's execution state, including its handle table and its admitted threads; ThreadExecution is one thread's kernel-visible launch and phase state beside the thread object itself.
        """#)

        DocText("Policy as a narrowing tree").docHeading(1).tocID("policy")

        DocText(#"""
        Job limits are a normalized kernel policy with one axis per resource: processes, threads per process, handles per process, memory footprint, CPU share, the realtime-deadline reservation ceiling, maximum quality of service, jetsam band, I/O rank, entitlements, denials and the kill-on-close bit. A child job is created only within its ancestry: every numeric axis tightens downward, entitlement bits intersect, denial bits union and kill-on-close can only tighten. The effective policy of a process is its own job's policy narrowed by every ancestor, computed once and cached, because the specification's rule is monotonic narrowing rather than independent per-level evaluation. Widening is never possible; a tighten operation that would widen any axis is refused whole rather than partially applied.
        """#)

        DocText(#"""
        Width axes have architectural ceilings that are not implementation capacity. Section 32 fixes threads per process at a default of 8,192 and an architectural maximum of 65,536, and the handle-table contract fixes the 20-bit handle index width. A job policy that states a wider width than the kernel can represent is invalid at creation, not merely unsatisfiable: the kernel never lets a job believe it granted width that cannot exist. Zero-valued width requests inherit the default narrowed by the ancestry ceiling, so a job created without a width statement still receives a representable one.
        """#)

        DocText("Accounting and usage").docHeading(1).tocID("accounting")

        DocText(#"""
        Usage is charged where the resource is consumed and rolls up the ancestry atomically with the charge itself. Process count, memory footprint and kernel object memory are the three usage axes. Kernel object memory is deliberately not process footprint: an object's lifetime is handle ownership, not the lifetime of whichever process created it, so object memory is charged to the object's owning job and ancestry at creation and reversed exactly once at reclamation, never moved by process teardown. It consumes the same memory ceiling as footprint does, because the specification's memory policy is about bytes a job is responsible for rather than bytes a process happens to use. A charge that would exceed any ancestor's ceiling fails before the resource exists; rollback of a failed creation is exact rather than approximate.
        """#)

        DocText(#"""
        A killed job remains non-empty until everything it accounts for has really left. Kernel memory that outlives the kill gates job removal exactly: the object reclamation edge, not the kill edge, is what finally empties the job. This is why object creation charges before identity is issued and object reclamation reverses only after the final reference release — the accounting edge and the lifetime edge must be the same edge, or teardown would double-count or leak.
        """#)

        DocText("Process standing and the return gate").docHeading(1).tocID("standing")

        DocText(#"""
        What a process's place in the job tree means for the rest of the kernel is its standing: the return gate (run, frozen or terminate), the jetsam band, the I/O rank, the CPU share, the realtime ceiling, the maximum quality of service and the memory footprint, all as narrowed by the complete ancestry. The scheduler reads the share and realtime ceiling, memory pressure reads the jetsam band and footprint, and the request queues read the I/O rank; no subsystem re-walks the job tree for itself. The return gate is the exact answer to the question every blocking kernel edge must ask before letting a thread return to userspace: a frozen process uses no CPU and stands first in line for memory reclamation, while a terminating process's threads are stopped rather than resumed.
        """#)

        DocText(#"""
        Job state operations are idempotent transitions with three honest outcomes. A state change reports whether any member's effective standing actually changed, whether the job's own bit changed but an ancestor already imposed the same effective state, or nothing changed at all. The distinction exists because scheduler kicks and memory-replacement hints must follow real standing changes rather than bit flips: freezing an already frozen job must not re-kick a thousand member threads, and freezing a job inside an already frozen ancestry must not kick any. Kill transitions compose the same way, and kill-on-close fires when the last closeable handle of the job object closes — the exact one-to-zero handle-count transition of the object header, never an object-reference approximation.
        """#)

        DocText("Process creation and teardown").docHeading(1).tocID("lifecycle")

        DocText(#"""
        Process creation is one edge with a fixed order. Backing shape is validated first — slot and cell counts within the job policy's widths, every thread slot empty, storage really present — because malformed backing must consume no entropy. Only then is the handle-table salt drawn from the composition's cryptographic entropy source, exactly once, with unavailability failing the whole creation closed rather than substituting a counter, a clock or any other predictable bits. The process object, its membership accounting and its handle table come into existence together; a refusal after the table's cells are initialized deinitializes exactly the cells it began, so failed construction publishes nothing and leaves dead storage reusable. Every process admits a fixed kernel-memory footprint at creation that can never be resized away while the process exists: it is the table and slot storage itself, before any memory-manager report.
        """#)

        DocText(#"""
        Teardown follows the specification's termination order. Handles close first, because in-flight operations and observers holding handle-derived routes must drain through exact cancellation; memory release follows handle closing and is committed once even if a later accounting edge must be retried; observer and job-accounting publication come last. Process-exit drain follows the live-handle chain of the table rather than scanning the slot array, because a job policy may reserve over a million handle slots and exit cost must be proportional to the handles that exist, never to empty reserved capacity. Detachment and job removal publish empty-job and dead transitions exactly once, and observerless teardown paths keep the same transitions publishable rather than silently dropping them.
        """#)

        DocText("Threads").docHeading(1).tocID("threads")

        DocText(#"""
        A thread's launch shape is validated before admission: a nonzero user entry, a user stack with an inaccessible guard of at least 64 KiB beneath it, a thread control block the architecture switch path preserves per thread, and a required shadow-stack payload of one eighth of the user stack, at least 16 KiB. Tarwin derives the initial user stack pointer from the top of the mapping, never the low base. Admission places the thread in its process's registry, and the process tracks phases — created, runnable, blocked, terminated — so cancellation, stop and exit operations can act on exact phase evidence rather than guessing at scheduler state.
        """#)

        DocText(#"""
        Thread registries scale like everything else in the package. The admitted-thread registry is an intrusive treap keyed by never-reused koid inside the already-pinned thread objects, so admission, start, stop, phase lookup and cancellation cost the live population logarithmically rather than scanning the process's reserved slot capacity. Process-exit stop publication traverses that treap iteratively in key order under the process task lock: deterministic, bounded without recursion and proportional to the threads that exist. The job and process-member registries use the same intrusive treap shape tree-wide, because the specification permits more than a million processes and no hot operation may scan unrelated population or capacity.
        """#)
    }
}
