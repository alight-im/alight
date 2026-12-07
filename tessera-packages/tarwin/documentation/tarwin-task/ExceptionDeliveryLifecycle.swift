import DocKit

/// Conceptual documentation for the execution-lifecycle owner of synchronous
/// exception lanes, handler-directed thread termination and unhandled-crash
/// process death.
@DocPage(title: "Exception delivery lifecycle", path: "tarwin/task/exception-delivery-lifecycle")
enum ExceptionDeliveryLifecycleGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        `ProcessExecutionLifecycle.deliverException` joins Tarwin's exception route to the execution states that own its lanes. A synchronous fault is offered first to the exact faulting thread generation, then to the live process, then to each ancestor job nearest-first, and finally to the system crash handler. The first lane that resumes or terminates the thread ends the walk. If no lane handles the fault, the process reporter and system crash-record edges run in order and the process death claim is then made as `.crashed`.
        """#)

        DocText("Lane identity follows execution lifetime").docHeading(1).tocID("lane-identity-follows-execution-lifetime")

        DocText(#"""
        Exception channels are object identifiers, but their use as exception lanes is execution state. A thread lane is therefore stored in the same generationed execution slot as the thread it names. It may be replaced while that generation is suspended, running or stopping; ending the generation erases the lane in the same edge. A stale token cannot install, clear or supply a lane after retirement, and an ended thread cannot be mistaken for a live handler owner merely because its fixed backing has not yet been reused.
        """#)

        DocText(#"""
        The process lane follows the wider process lifetime. It can be changed only while the process is unclaimed, and the first process-death claim erases it in the same serialized mutation that condemns the member threads. This prevents a late route from resuming or selectively killing members of a process whose exit, kill, job kill, crash or jetsam claimant has already won. Endpoint rights, send capacity and channel lifetime remain with the object and IPC systems; this composition owns only the exact attachment of those identifiers to execution lifetime.
        """#)

        DocText("Streaming the job chain").docHeading(1).tocID("streaming-the-job-chain")

        DocText(#"""
        The job half of the route has variable ancestry depth. Copying that chain into scratch storage before delivery would either impose an artificial depth limit or make an unsuccessful copy impossible to resolve honestly on the trap path. `JobTable.forEachExceptionChannel` instead streams nonzero job lanes nearest-first, and the router stops the stream as soon as a lane handles the fault. The walk costs the live ancestry actually offered, never job-table capacity or unrelated jobs, and uses no allocation.
        """#)

        DocText(#"""
        The older buffered collector remains useful for diagnostics and tests that need the whole chain as a value. The behavioral parity test proves both forms produce the same nearest-first order. Production delivery uses streaming so fixed trap-path storage holds only the message, registers and frame-pointer backtrace required by the specification.
        """#)

        DocText("Termination at the trap boundary").docHeading(1).tocID("termination-at-the-trap-boundary")

        DocText(#"""
        A handler that answers terminate-thread is not the same as `Thread.kill`. The faulting thread is already stopped in the kernel at its synchronous exception boundary and cannot execute another user instruction before the answer is applied. `endThreadAtException` therefore ends it immediately rather than inventing a second safe-point round trip. Its end cause is `.exceptionTerminated`, distinct from voluntary exit, direct kill and process termination.
        """#)

        DocText(#"""
        That thread end still uses the one process-membership accounting edge. If other members remain live, the process continues without a death claim. If the terminated faulting thread was the last live member, process termination is the ordinary `.lastThreadExited` consequence. Exception-directed thread termination never becomes a seventh process death cause and never rewrites a claimant that already won.
        """#)

        DocText("Unhandled faults become crash death").docHeading(1).tocID("unhandled-faults-become-crash-death")

        DocText(#"""
        When every lane is absent or unavailable, the composition first offers the process-registered reporter write, then records the system crash report, and only then claims process death. A reporter or record sink that cannot accept the report does not keep the process alive: that evidence is diagnostic, not a termination veto. The `.crashed` claim then sweeps active members exactly like every other external process death claim, except that the faulting thread itself is already known to be at a safe point. Independent running members still owe their architecture or scheduler safe points, so termination effects remain blocked until they are quiescent.
        """#)

        DocText(#"""
        Reporter registration is deliberately separate from the decision lanes. `Crash.setReporter` is part of the lifecycle syscall surface and is routed by `LifecycleCalls` to the crash-reporter provider exactly once; the provider proves the channel handle, Write right and `tessera.debug.crash` entitlement before registration. A reporter never resumes or terminates a thread, so it is not stored as a lane and cannot outvote the lane order above. Its registration ends with the process, while the unhandled-fault composition consumes it only as the first diagnostic write before crash death.
        """#)

        DocText("Capture composition").docHeading(1).tocID("capture-composition")

        DocText(#"""
        `captureAndDeliverException` joins the frame-pointer capture owner to routing. The ISA comes from the admitted thread contract, not from the host machine or a caller preference. Capture uses the memory owner's fault-safe exact word reads, preserves malformed or truncated-chain evidence, and builds the exception message with the interrupted program counter as element zero of the backtrace. Invalid capture evidence neither offers lanes nor manufactures a crash claim; the returned terminator says exactly why no routable message existed.

        The deferred-evidence overload is the architecture composition seam. It proves process liveness, token generation and running state before invoking the machine projection closure, so a late or bogus token causes neither trap-frame projection nor user-frame reads. Only after that ownership proof does the closure receive the admitted ISA and exact thread pointer and produce capture evidence from pinned storage, letting machine composition reject a frame that belongs to another execution generation before it is copied.
        """#)

        DocText("Canonical register evidence").docHeading(1).tocID("canonical-register-evidence")

        DocText(#"""
        Section 11.4's “registers” are not whichever words one architecture happens to leave in a trap allocation. `ExceptionRegisterSnapshotShape` fixes one exact user-exception register layout for each ISA: aarch64 carries x0 through x30, SP, ELR, SPSR, ESR, TPIDR, floating-point control/status, user GCS and permission-overlay state; x64 carries the integer registers, RIP, flags, selector/control fault words, user CET state, XFD error and FS base; rv64 carries x1 through x31, exception control words, floating-point CSR and user shadow-stack state. Vector and SIMD register bodies remain context-switch machine state and are not duplicated into every diagnostic message.
        """#)

        DocText(#"""
        Shape validation is deliberately structural. Corrupted contents are themselves crash evidence, but a wrong word count cannot be interpreted as this thread's ISA at all. Capture therefore rejects that input before its first fault-safe frame read. Because the snapshot is the authority for the interrupted program counter and starting frame pointer, capture also refuses independently decoded trap scalars that disagree with it rather than routing mixed machine state. Direct lifecycle delivery rejects a wrong-shaped payload before any exception lane is offered. `ExceptionRegisterSnapshot` copies a validated payload into fixed inline storage for a channel sender or crash-report writer that must retain evidence after borrowed trap storage is reused. `ExceptionRegisterSnapshotWire` provides the canonical little-endian version-one byte form, validating reserved bytes, ISA and exact record length before constructing owned state.

        Page-fault exceptions keep the memory owner's exact terminal meaning. `LifecyclePageFaultExceptionProjection` maps no mapping to an unmapped-page fault, access denial to a permission fault and tag failure to the tag-check runtime fault without resampling memory. A guard hit becomes the stack-overflow runtime fault only when the guarded mapping base is the faulting generation's immutable user-stack base; a guard around any other mapping remains an ordinary unmapped access. Backing failure is preserved as distinct terminal memory evidence rather than being misreported as either user failure, and a stale token is invalid before classification.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        Host tests cover lane order, lane erasure, handler-directed termination, last-thread process death, lifecycle routing of reporter registration, reporter, crash-record and death-claim ordering, trap safe-point evidence, malformed capture evidence, buffered/streamed job-chain parity and a 1,024-deep job ancestry routed without scratch storage. They do not themselves implement IPC channel delivery, crash-report serialization, architecture trap entry or object-rights validation. Those owners consume this boundary; the execution lifecycle supplies the exact ordering and identity rules they must preserve.
        """#)
    }
}
