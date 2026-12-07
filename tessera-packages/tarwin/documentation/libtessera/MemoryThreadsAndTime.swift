import DocKit

/// Conceptual guide to memory, thread and time composition in LibTesseraNative.
///
/// This page records the invariants that keep three apparently separate
/// subsystems one native contract: memory objects supply the storage, thread
/// creation turns that storage into a running architectural context, and the
/// time page gives the resulting threads their no-trap clock.
@DocPage(title: "Memory, threads and time", path: "tarwin/libtessera/memory-threads-time")
enum LibTesseraMemoryThreadsTimeGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Memory, thread creation and time are one composition in the native backend even though their public calls sit in different sections of LibTessera. A thread is not an address the kernel jumps into: it is a guarded reservation, backing Memory objects, initialized thread-local storage, a control block, an optional trace ring, a suspended kernel thread object and a start operation. A clock is not a hidden system call: Monotonic, Boottime and Realtime are publications in the kernel-owned time page, read with the architectural counter after a sequence-checked snapshot.
        """#)

        DocText("Memory ownership").docHeading(1).tocID("memory-ownership")

        DocText(#"""
        A Memory object is the only mappable byte container. Its handle rights govern byte copies, slicing, resizing, mapping and cache-policy changes; a mapping is an address-space extent whose authority is fixed when it is made. LibTessera validates only shapes the caller owns: zero lengths, impossible offsets, unknown option bits and protection forms Tarwin can never represent. It does not duplicate the kernel's judgments about object lifetime, rights, quota, backing, placement collisions, driver memory or executable-memory entitlement.
        """#)

        DocText(#"""
        Page granularity is deliberately not guessed. Tarwin targets 4 KiB and 16 KiB pages, so only a shape that cannot be a whole number of pages on either target is refused locally. A 4 KiB extent on a 16 KiB machine enters the kernel and receives the kernel's exact refusal. System.info is the only authority for the running page size; memory code never hard-codes the host's size into behavior.
        """#)

        DocText(#"""
        `memoryInfo` is the memory object's typed version-1 `Object.info` view, not a separate memory query. The reader requires the complete fixed record, defined option bits, a cache-policy enumerant the train defines, committed bytes no larger than the object's extent and zero reserved bytes. A malformed kernel answer is `BadState`: treating it as a smaller or partially valid memory object would turn producer corruption into application-visible capacity evidence.
        """#)

        DocText(#"""
        Reservations are placement capability, not backing. `memoryReserve` takes an explicit nonzero power-of-two alignment, and a nonzero dynamic hint is the lowest acceptable byte rather than a demand. Fixed mappings are exact and must already be inside a reservation. The library passes the kernel's address answer through unchanged; it never scans memory or chooses an address itself, because doing so would weaken randomization and hide collision diagnosis.
        """#)

        DocText("File mappings").docHeading(2).tocID("file-mappings")

        DocText(#"""
        `memoryMap` accepts either a Memory object or a File handle. The distinction is not a client-side convenience: LibTessera transmits the same handle word and the kernel's memory call owner resolves the object type exactly once. For a file it acquires the stable pager snapshot behind the pinned File object, creates the file-backed memory object and records the caller-visible file identity for later `memoryQuery` evidence. A short file therefore has no partial mapping beyond its rounded page occupancy, while a shared writable mapping requires Write on the file just as it does on memory.
        """#)

        DocText(#"""
        A private file mapping is the important exception to writable authority. Write access is not required because bytes written through the private view belong to the copy-on-write clone and never reach the file. The query record still names the original file and offset; the clone is implementation ownership, not a second object capability exposed to the caller. LibTessera must not pre-decide either rule locally: rights, pager availability, object occupancy and cleanup are the memory composition's serialized judgments.
        """#)

        DocText("Thread creation as memory composition").docHeading(1).tocID("thread-composition")

        DocText(#"""
        `ThreadRuntime` is built from the machine's real page size and the contract's default stack size. It reserves one contiguous address extent per thread: guard, stack, separation page, TLS/control area and trace/enable-map area. Separate Memory objects back the writable pieces so object rights remain precise. The initial TLS image is copied before the thread can run, the thread control block names the runtime record and cleanup state, and no uninitialized backing byte is exposed as a TLS template.
        """#)

        DocText(#"""
        Creation is ordered to make failure recoverable. The library reserves and maps memory, initializes user-visible state, creates the kernel thread suspended, names and classifies it, duplicates the wait authority needed for safe reclamation, starts it and only then publishes the trace association. If a middle step fails the partially created thread is terminated and the reservation is reclaimed only after the kernel proves termination. Closing a handle early is not proof of termination and never authorizes unmapping.
        """#)

        DocText(#"""
        Reclamation uses the same rule in the normal path. An exited thread is linked on the runtime's intrusive reclamation list before it exits. A reclaimer waits for the kernel object's terminated state with a poll, then unmaps the exact reservation. A thread that has not terminated is returned to the list; a kernel error that prevents proof of termination conservatively leaves the reservation rather than risking reuse of memory a thread still executes on.
        """#)

        DocText("Time as shared evidence").docHeading(1).tocID("time-evidence")

        DocText(#"""
        The time page is a seqlock-like publication. A reader takes the architectural counter and the clock parameters between sequence reads and accepts only a complete, same-version snapshot. Monotonic and Boottime are counter conversions; Realtime additionally uses the published offset and synchronization state. Process and thread CPU clocks cannot be derived from a shared page and remain kernel calls. A suspended or unpublished clock is unavailable, never a locally invented time.
        """#)

        DocText(#"""
        Timers are kernel objects because sleep, wake and exact deadline ordering are scheduler state. Their creation and arming are synchronous or submission-ring operations as the contract specifies, but reading the current time on the fast path never enters the kernel. Tests therefore count gate entries: a shared-page read that traps even once is not the fast path the specification requires.
        """#)

        DocText("Invariants for changes").docHeading(1).tocID("invariants")

        DocText(#"""
        Every change in this subsystem must preserve four facts. First, user memory is never interpreted before its length and canonical wire shape are known. Second, object lifetime and rights are kernel judgments, not client policy. Third, a thread reservation is reusable only after kernel termination evidence. Fourth, a shared page is evidence only as a complete publication; half a snapshot is retried within its bounded rule or refused, never repaired into plausible data.
        """#)

        DocText(#"""
        The required evidence is behavioral. Kernel-provider parity tests run the exact marshalled words through production decoders on aarch64, x64 and rv64 argument passing. Host compositions prove failure ordering and cleanup state. The target probe proves the real trap boundary and the no-trap fast paths. Scale benchmarks cover thread creation and reclamation, TLS initialization, owner-lock behavior, time-page reads and timer submission shapes rather than asserting incidental constants.
        """#)
    }
}
