import DocKit

/// Conceptual guide to the kernel's fixed system crash-report publication
/// region and crash-handler consumption contract.
@DocPage(title: "Tarwin system crash report store", path: "tarwin/syscall/crash-report-store")
enum CrashReportStoreGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A process crash has two diagnostic destinations with different ownership. The process's registered reporter receives the channel event it can observe before termination. Independently, the kernel records one system crash report for the crash-handler service after exception routing fails or memory-error termination wins. The system record is evidence of last resort: a closed reporter, a full reporter queue or a reporter bug must not erase it.
        """#)

        DocText("Fixed publication region").docHeading(1).tocID("region")

        DocText(#"""
        `KernelCrashReportSpace` publishes through one pinned region: a directory page followed by a fixed number of fixed-capacity slots. Each slot carries a sequence and committed length, then the canonical tarwin-trace crash-report container. The report itself is commit-last, and the slot sequence is released only after the committed bytes validate as one whole container. A reader therefore never treats partially written mandatory evidence as a crash report.
        """#)

        DocText(#"""
        The region is bounded by composition, not by crash history. Application and developer-team identities are the process identity's canonical little-endian u64 values, with a zero team represented as no team identifier. Register bytes are the architecture's ordered u64 snapshot in little-endian byte form. Mandatory identity and register evidence must fit whole; only the tail of the frame-pointer chain may be dropped for capacity, and the container's truncation bit makes that loss explicit.
        """#)

        DocText("Recording ownership").docHeading(1).tocID("recording")

        DocText(#"""
        `KernelCrashReportRecorder` is the production join between exception evidence and the canonical format. It derives the report reason with the same cause/TIR packing as the reporter channel: low sixteen bits name the canonical cause, high sixteen bits carry the TIR runtime code, and memory error is cause fifteen with no TIR code. Process signing facts come from exact process state through `KernelCrashReportMachine`, never from bytes controlled by the crashing thread.
        """#)

        DocText(#"""
        The exact-process `ExceptionMachine.recordCrash` implementation supplied to a machine that also conforms to `KernelCrashReportMachine`, and the corresponding `MemoryErrorMachine.recordMemoryErrorCrash` implementation, allocate nothing, take only the crash-report space's innermost spin lock and perform one bounded slot write. The older one-argument exception hook remains as a source-compatible legacy path for existing machine implementations. This is required for memory errors in particular: termination holds the victim process lock across diagnostic writes so settlement cannot remove the truth first. A full or malformed diagnostic store therefore cannot keep a victim process alive.
        """#)

        DocText("Service consumption").docHeading(1).tocID("consumption")

        DocText(#"""
        `KernelCrashReportReader` resumes at the service-visible tail, clamped to the oldest report still retained, so a replacement crash handler neither replays consumed evidence nor scans crash history. Reading validates the whole canonical container before lending its bytes; accepting is a separate operation because acceptance advances the tail that lets the kernel reuse the slot. The tail only moves forward, so overlapping replacement services cannot rewind consumption and replay evidence. The composition marks the service attached before draining begins, so an unconsumed lent report cannot be overwritten while it is copied. A crash-handler service must copy or otherwise archive the evidence before accepting. Malformed slot metadata or report bytes fail closed as invalid evidence rather than being skipped silently. A tail outside the possible range is never proof of consumption: the kernel treats it as no consumption rather than reusing evidence slots on corrupted service state.
        """#)

        DocText(#"""
        `KernelCrashReportService` is the production drain contract over that reader. Each step copies one validated report into caller-pinned service scratch, validates the copy again and only then offers it to the archive sink. If the sink refuses, the shared tail does not move and a later step revalidates and offers the same pending report; if scratch cannot hold the complete report, nothing is consumed because partial archival would misrepresent crash evidence. Circular overwrite is surfaced as an explicit skip to the oldest retained sequence, after which the next step drains that report. Acceptance advances the tail only after the sink has accepted the stable copy.
        """#)

        DocText(#"""
        Attendance controls overwrite policy. While detached, a full bounded ring keeps the newest crash evidence by overwriting the oldest slot. Once the service attaches, a full ring drops the new report and counts the loss instead of destroying unconsumed evidence. The waiting word closes the service sleep race: the service announces waiting, re-reads, and the publishing kernel clears the word and invokes the machine wake hook when a report arrives.
        """#)

        DocText(#"""
        The cost contract is one report, not system history. Recording copies at most one bounded payload and updates a constant number of words; service draining copies and validates at most that one payload before one bounded tail update. Neither path scans slots, processes, exception lanes or past reports, so diagnostic cost does not grow with uptime, crash count or ring history.
        """#)
    }
}
