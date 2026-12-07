import DocKit

/// Conceptual guide to native launch transport and the kernel diagnostics
/// rings exposed through the system-call layer.
@DocPage(title: "Tarwin launch and diagnostics", path: "tarwin/syscall/launch-diagnostics")
enum LaunchDiagnosticsGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Launch and diagnostics are opposite directions across the same boundary. Launch moves carefully narrowed authority from a parent through a privileged Launcher into a child. Diagnostics moves carefully bounded evidence out of kernel execution into pinned user-readable rings. Both are fixed-memory transports: neither may allocate proportionally to hostile input, retain arbitrary object references, or turn a full queue into implicit global backpressure.
        """#)

        DocText("Launch as a capability transaction").docHeading(1).tocID("launch")

        DocText(#"""
        `Process.launch` does not create a process directly. It validates the executable, optional job and startup entries, copies the bounded entry list into a launch record, reserves exactly one completion and moves the startup capabilities out of the parent's table. The executable must have Read and Execute, a selected job Manage and the argument memory Read. Ordinary startup entries carry the rights mask that will narrow the child's handle. The operation fails before queueing if any proof or reservation cannot be made, so a queued request is a self-contained transaction.
        """#)

        DocText(#"""
        The Launch resource is service authority. `Launch.next` proves that authority, takes the oldest queued request and installs its moved capabilities into the Launcher's table. The wire request has a fixed 128-byte header followed by at most 259 sixteen-byte startup entries. Requiring the caller's output capacity to cover the largest request is deliberate: the Launcher cannot meaningfully process a truncated authority transfer, and partial capability delivery would create recovery states the ABI does not define.
        """#)

        DocText(#"""
        `Launch.complete` finishes the transaction. Success moves the child process handle and the parent's end of the private channel out of the Launcher's table and into the parent's table, narrowing the process handle to Wait, Inspect, Manage and Duplicate. Error completion moves no success handles. Cancellation, a dead parent, a closed completion port and a full parent table are distinct implementation outcomes, but no outcome may duplicate or leak the moved grants. A generationed launch id prevents an old answer from being applied to a reused record.
        """#)

        DocText(#"""
        Process termination is part of the same ownership transaction, not an external cleanup pass. `LaunchTerminationMachine` is the composition adapter that intercepts the task space's once-only termination edge and settles the process's launch chain before delegating machine teardown. Queued and taken records are claimed under the same lock that arbitrates `Launch.next` and `Launch.complete`; exactly one side therefore owns each record. The head of that chain lives beside the pinned process state, so termination walks only the dying parent's records and never scans unrelated machine-wide launch traffic. Cancellation drops grants still held by a queued record, consumes its completion reservation with Cancelled when delivery is possible, repays the parent's pending-launch count and releases the parent reference. Records already being delivered or answered belong to those active Launcher calls, but they do not escape termination: cancellation first publishes a per-process bit, and a delivery that later tries to requeue or enter the taken list concedes the race, cancels the operation and finishes the record. Termination must never leave a launch record pinning a dead parent or holding startup capabilities indefinitely.
        """#)

        DocText("Kernel diagnostics rings").docHeading(1).tocID("diagnostics-rings")

        DocText(#"""
        `KernelDiagnosticsSpace` owns pinned page-aligned log, trace and enable-bitmap regions. The log ring is the kernel's global Tarwin User Log format; the trace ring is divided into fixed per-CPU slabs of the Tarwin User Trace Ring format. Region geometry is validated at construction and the memory is zeroed once. Readers do not synchronize with writers through locks: published cursors are atomically ordered evidence and unconsumed records are never overwritten.
        """#)

        DocText(#"""
        `Log.write` validates severity, bounded lengths and the UTF-8 encoding of the subsystem, category and message after copying them into kernel memory. Post-copy validation is essential: LibTessera also checks its input before trapping, but another user thread can mutate those pages during entry, so only the kernel snapshot is trustworthy wire content. The kernel then serializes ring writes, preserves user-cursor read positions and wakes the log service when one is registered. A full ring drops the oldest record rather than the newest. The logger service is deliberately outside the ring layer so the syscall path remains bounded and does not inherit service backpressure.
        """#)

        DocText(#"""
        `Trace.begin`, `Trace.end`, `Trace.instant`, `Trace.counter` and `Trace.flow` are gated by the shared enable bitmap and the caller's `tessera.trace` entitlement. Their category and name strings are validated after the same kernel-copy step as log fields, so a disabled category is a cheap drop but can never become a cover for malformed ring content. An enabled event validates its kind, name and argument shape, writes the fixed 272-byte TUTR slot when the CPU slab has room and otherwise increments that slab's loss counter. Instant events may carry a name without a duration; begin/end pairing is validated at write time. `UserTraceReader.serviceRing` gives the trace service a validated drain of each fallback CPU ring: it resumes a replacement service at the published tail, copies one slot into stable storage before validation, reports malformed evidence in place and moves the shared tail only after the service accepts the event. User trace-ring Memory object creation, mapping and thread association remain composition responsibilities above this kernel ring implementation.

        `UserLogReader.serviceRing` applies the same service-drain rule to user-log records. Log records are variable sized and the ring is deliberately lossy, so there is no shared service tail to release; the drain cursor is local service state and an overrun resumes at the kernel-published oldest whole record. Within that constraint the service contract is exact: one record is copied into fixed storage before validation, malformed bytes are reported in place rather than skipped, sink backpressure leaves the cursor unmoved, and accepted evidence carries no reference back to mutable shared memory. The sequence gap then remains the precise measure of records the lossy ring dropped.

        System crash reports use a stricter fixed-slot form because their tail controls kernel slot reuse. `KernelCrashReportService` copies one validated report into pinned service scratch, validates that copy again and offers it to the archive sink. A refusal is backpressure rather than consumption, an undersized scratch consumes nothing, circular overwrite is an explicit skip to the oldest retained sequence and the monotonic shared tail moves only after acceptance. Replacement crash handlers therefore resume without replay or scanning, while a full diagnostic store still never delays mandatory process termination.

The service-side drain API preserves those distinctions rather than flattening the three transports into one ring. `UserLogServiceRing`, `UserTraceCallServiceRing` and `KernelCrashReportService` can drain whole available work through repeated validated steps without weakening their terminal conditions: malformed bytes stay malformed, sink refusal stays backpressure and crash overwrite loss is reported before the drain resumes. Their sleep preparation is the exact drain/announce/drain sequence. The first pass proves no evidence was already pending, the announcement publishes service intent, and the second pass catches work published during that announcement before the service parks.
        """#)

        DocText("Kernel-log ownership and attendance").docHeading(1).tocID("kernel-log-ownership")

        DocText(#"""
        `KernelDiagnosticsLog` is the composition boundary for the kernel log itself. The raw log object needs boot-pinned storage that combines private producer state with the canonical shared ring; those two parts have different publication rules. The diagnostics owner therefore exposes only the canonical ring region for the logger service's Memory object. Mapping the whole allocation would make mutable kernel producer state user-visible and break the one-writer invariant. Attendance is equally part of correctness: while no logger is attached the ring is unattended and the kernel consumes old entries so the newest evidence survives for a replacement logger or panic tail; once a live logger attaches, unread evidence is preserved and a full ring reports bounded backpressure.
        """#)

        DocText(#"""
        TARWIN-S0001 crosses the same boundary in the opposite direction. Dispatch decides that an instruction outside the process's LibTessera executable range is not a system call and terminates the process; diagnostics does not perform that termination. `KernelDiagnosticsLog.reportDispatch` turns only the `terminateBadOrigin` outcome into the catalogue report whose subject is the terminating process and whose detail is the refused instruction address. Successful thread or process exit and every ordinary returned call are not diagnostics and produce no log entry.

        The exact architecture entries are composed through `dispatchExactArm64EL0WithDiagnostics`, `dispatchExactX64SyscallWithDiagnostics` and `dispatchExactRv64EL0WithDiagnostics`. These adapters deliberately do not reimplement origin decoding or termination policy: they call the exact dispatcher, preserve its outcome and observer behavior unchanged, and synchronously write one bounded report only when that outcome is `terminateBadOrigin`. Their process koid, CPU slot and monotonic timestamp come from kernel state the trap path already owns. Report detail is the instruction address tested by the origin proof, reconstructing it from return-PC architectures; only a PC too malformed to reconstruct is reported as raw trap evidence. This closes the composition gap between two correct halves — a dispatcher that knows the bad-origin edge and a diagnostics owner that knows the ring — without making mandatory process termination depend on an optional logger service.
        """#)

        DocText("Panic, debugger and release composition").docHeading(1).tocID("remaining-composition")

        DocText(#"""
        Panic capture, dump writing and debugger transport are intentionally separable. Kernel code records panic evidence and stops processors through the platform composition; the dump writer and debugger stub consume that evidence without making ordinary system calls depend on their availability. Network transport, NMI stop routing and release-image exclusion are integration policy, not optional add-ons in a production image. Their absence must be visible as composition evidence rather than inferred from the presence of ring primitives.
        """#)

        DocText("Evidence").docHeading(1).tocID("evidence")

        DocText(#"""
        Host tests cover launch validation, FIFO ordering, generation reuse, completion ownership, ring geometry, loss accounting, cursor preservation and enable filtering. The remaining high-value evidence is end-to-end: a real Launcher consuming `Process.launch`, a booted diagnostics service draining rings, and a target debugger/dump composition proving that failure paths retain evidence without deadlocking kernel execution.

        The kernel halves of launch and diagnostics are kernel-profile modules: `tests/check-kernel-profile.sh` compiles `TarwinLaunchKernel` and `TarwinDiagnosticsKernel` — with the stream and work-interval kernel modules of the same layer — as freestanding Embedded Swift on all three reference ISAs and holds them to the section 8.1 rules, including the TARWIN-K0003 requirement that every `unsafe` expression carry the invariant that makes it sound (decision EX-222). The invariants name the precise proof each access leans on: record and slot cells of the pinned slab reached under the record's lock, grant headers held for the handle table's read epoch and dropped exactly once, and machine adapters that forward arguments unchanged to the machine they wrap.
        """#)
    }
}
