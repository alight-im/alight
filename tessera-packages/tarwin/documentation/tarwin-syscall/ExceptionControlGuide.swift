import DocKit

/// Conceptual guide to Debug-resource exception-lane control and exact
/// exchange answers.
@DocPage(title: "Tarwin exception control", path: "tarwin/syscall/exception-control")
enum ExceptionControlGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin routes an exception through lanes in a fixed order: the faulting thread, its process, each owning or enclosing job upward, and finally the system crash handler. A lane is useful only when a handler channel is attached to it. The train-private Debug control calls are that attachment boundary: they turn object authority into an exception route without introducing a second public exception object type.
        """#)

        DocText("Authority and lane selection").docHeading(1).tocID("authority")

        DocText(#"""
        `Debug.bindException` and `Debug.unbindException` are authorized by object identity: the first handle must be the registered Debug resource, not merely any resource or a handle with the right shape. The subject handle names the lane directly. A thread subject attaches the thread lane, a process subject attaches the process lane and a job subject attaches that job lane. There is no mode integer because an integer could disagree with the object and would need to be checked against the same identity anyway.
        """#)

        DocText(#"""
        The subject needs Inspect: the Debug resource is the observability authority, while Inspect proves that the caller names the subject through a handle it may know. The exception channel needs Write because the kernel writes exception offers through it. Replacing a lane is atomic and drops the previous handler reference through the normal object-retirement path; detaching an absent lane is NotFound rather than success.
        """#)

        DocText("Exact exchanges").docHeading(1).tocID("exchanges")

        DocText(#"""
        `Debug.answerException` is deliberately separate from the authority-bearing bind operation. The binder has already selected the handler object; the answerer proves it holds that object by presenting a handle with Read. It also presents the faulting thread koid, the never-reused exchange serial and a response. All three pieces of evidence must match one open exchange in the kernel's fixed exchange table. This is what makes answers exactly once under handle duplication, stale messages, concurrent unbind and handler replacement.
        """#)

        DocText(#"""
        Response zero means unhandled, one means resume the thread and two means terminate the thread. Any other response word is malformed input before the exchange machinery runs. An unhandled answer is not delivery failure: routing resumes at the next lane in Tarwin's order. A missing or already answered exchange is NotFound, while exhaustion of the bounded lane or exchange slabs is OutOfMemory rather than a handle-table error.
        """#)

        DocText("Ownership boundaries").docHeading(1).tocID("ownership")

        DocText(#"""
        The provider validates wire arity, response encoding and error numbering. `KernelTaskContext` resolves handles atomically enough to keep type and rights tied to one publication, constructs the lane from the pinned subject object and delegates all lane and exchange ownership to `KernelExceptionSpace`. The space owns reference counting, replacement, destruction-time removal, sleeping and waking. No operation scans unrelated lanes, processes or exchanges: cost is a constant number of handle lookups plus hashed lane or exchange lookup.
        """#)

        DocText(#"""
        The system crash-handler lane is not part of this Debug interface. Boot binds it as a kernel entry because its authority is the kernel's own failure policy, not a user-held Debug resource. `Crash.setReporter` likewise remains the process fatal-fault reporting path: it may observe a crash after exception routing, but it is not a debugger attachment and cannot resume or terminate the faulting thread.
        """#)

        DocText("Memory-fault causes").docHeading(1).tocID("memory-fault-causes")

        DocText(#"""
        Architecture ports decode machine syndromes into their own memory-fault values while deliberately staying below TarwinMM. `TarwinFaultJoin` is the single composition join that revalidates those access, origin and cause tags into `PageFault` and then revalidates either TarwinMM's `PageFaultException` or the production coordinator's parallel `VirtFaultException` before translating it into an `ExceptionCause`. It does not infer a cause from raw machine registers and it does not erase architecture evidence: aarch64 guarded-control-stack, x64 shadow-stack and rv64 Zicfiss violations remain `.shadowStack` even when the memory manager classified the address as permission or unmapped.
        """#)

        DocText(#"""
        Guard translation is ownership-sensitive. A fault in the guard below the faulting thread's own stack mapping is `.stackOverflowGuard`; the same memory-manager outcome for another mapping is `.pageNotMapped`. A backing failure resolves as its own evidence rather than any user exception because it is not proof that the thread made a bad access: pager, signature, decompression and swap failures must follow the composition's backing-error or memory-error policy rather than masquerading as permission or missing memory.
        """#)

        DocText("Control and instruction faults").docHeading(1).tocID("control-fault-causes")

        DocText(#"""
        Faults that never enter the memory manager — alignment violations, undefined instructions, breakpoints, control-flow and shadow-stack violations, aarch64 tag checks — join through the same package rather than through TarwinMM. Each architecture port classifies its machine evidence into a coarse user-fault kind, and `TarwinFaultJoin`'s control-fault resolution converts that kind plus the faulting program counter into the canonical `ExceptionCause` in one place for all three architectures. The composition never re-derives a cause from raw machine registers.
        """#)

        DocText(#"""
        The `.tirtrap` trap-site table is consulted only for trap-instruction-capable kinds — undefined instructions and debug-class faults — and is injected as a program-counter-to-code closure so the join has no dependency on the loader. A registered site with a nonzero code is a `.tirTrap` carrying that TIR runtime code; a miss falls through to the plain architectural cause. Because a hardware breakpoint, watchpoint or software step is architecturally merged with `brk`/`int3`/`ebreak` evidence and Tarwin exposes no user watchpoint machinery, non-trap debug evidence resolves as `.breakpoint`. An architectural forward-edge violation is `.controlFlow` without a runtime code: the same CET or pointer-authentication mechanism guards every user image, so it is never proof that TIR's own forward-edge check fired — TIR-tagged evidence comes only from the trap-site table.
        """#)

        DocText(#"""
        Evidence the specification does not name is never coerced into a named cause. Arithmetic traps, floating-point access failures, physical memory-access faults, security-violation classes, unsupported execution states, unknown future encodings and memory faults misrouted past TarwinMM resolve as explicit `unmappedEvidence` whose crash policy the composition owns. This fail-closed boundary keeps a divide error or an access fault from masquerading as an undefined instruction or a permission failure, the same discipline the memory join applies to backing failures.
        """#)

        DocText("Exception event wire contract").docHeading(1).tocID("wire-contract")

        DocText(#"""
        An offer placed on a lane's channel is a channel wire-format-v1 event named `TarwinException/offer`. Its transaction word is the never-reused exchange serial, the same evidence later presented to `Debug.answerException`. The body carries the cause, lane, optional TIR runtime code, faulting thread and process identities, faulting address, lane subject, architectural register snapshot and frame-pointer return PCs. It carries no handles.
        """#)

        DocText(#"""
        The encoding has one spelling for each logical exception. A TIR trap carries its nonzero trap code; machine faults that section 11.4 maps to runtime integrity checks carry that code; untagged machine faults carry zero. Reserved bits, trailing bytes, inconsistent cause/code pairs and lane subjects that disagree with the lane kind are malformed input, not alternate interpretations. This exactness lets a debugger treat decoding failure as evidence of corruption rather than silently answering the wrong exchange.
        """#)

        DocText("Crash reports").docHeading(1).tocID("crash-reports")

        DocText(#"""
        When every lane passes on an exception, the process's registered crash reporter receives a separate unsolicited event named `TarwinCrash/report`. It is not another exchange and cannot be answered: its transaction word is zero, its body is LibTessera's CrashReport shape, and its single reason word packs the canonical cause and TIR runtime-code evidence. A memory-error termination has its own cause spelling because it is not a synchronous-fault lane. Registers remain the architecture's ordered u64 snapshot and the backtrace remains frame-pointer return PCs.
        """#)

        DocText(#"""
        The same channel-machine primitives carry crash reports through the production bounded queue. The write still happens before termination and still cannot block termination behind a full diagnostic channel. Whether that process report succeeds or fails, the system crash report is recorded in the diagnostics package's fixed commit-last slot region for the crash-handler service. Exact channel decoding rejects nonzero transactions, reserved padding, ambiguous cause/code pairs, non-word register bytes, truncation and trailing bytes, so a receiver never mistakes a damaged report for a second valid interpretation.
        """#)

        DocText(#"""
        System recording is not a second exception lane and does not allocate diagnostic memory at crash time. `KernelCrashReportSpace` owns fixed slots whose payload is the canonical tarwin-trace crash container; mandatory identity and register evidence is written whole or the report is rejected, while only the tail of a bounded frame chain may truncate. `KernelCrashReportRecorder` joins exception or memory-error evidence to the exact process signing identity and the production `ExceptionMachine`/`MemoryErrorMachine` hooks. The memory-error form uses the same innermost bounded write while the victim process lock is still held. `KernelCrashReportService` is the drain-side half of the same contract: it copies one validated report into pinned service scratch, validates the copy, leaves sink backpressure unconsumed, exposes circular overwrite as an explicit skip and moves the shared tail only after the archive accepts the stable copy.
        """#)

        DocText("Memory-error crashes").docHeading(1).tocID("memory-error-crashes")

        DocText(#"""
        An uncorrectable memory error is not routed through the synchronous exception lanes. The memory-error owner proves which user processes map the poisoned page, retires that page and terminates each process through `KernelTaskSpace.terminateForMemoryError`. The process itself still terminates with LibTessera's ordinary `Crashed` reason; MemoryError is carried in the crash report's reason word, and the report's faulting-address field names the retired system physical page.
        """#)

        DocText(#"""
        The termination operation owns the ordering that makes the report truthful. It first holds the process reporter reference, then claims the process's once-only termination edge. Only the winner of that edge writes the reporter and records the system crash. The victim process lock remains held across both bounded diagnostic writes, so a last thread that stops in the same instant cannot settle the process or remove the reporter lane first; settlement takes the same lock. A process already exiting for another cause therefore does not acquire a false memory-error report, while a full or closed reporter channel cannot keep the winning memory-error termination alive.
        """#)

        DocText(#"""
        Every memory-error report still contains a proved thread register snapshot rather than invented zero state. The memory-error owner supplies the interrupted consumer when it has one, or a stopped thread frame whose user state the scheduler owns for another process mapping the page. This boundary keeps physical-page ownership and architectural evidence exact without making the crash reporter understand machine-check banks or RAS records.
        """#)

        DocText("Kernel channel transport").docHeading(1).tocID("transport")

        DocText(#"""
        The kernel does not ask every composition to reimplement the offer transport. `ExceptionChannelMachine` supplies two narrow primitives, scratch exclusive to the faulting thread and locked access to the channel pair owning the exact handler object, and the shared implementation encodes the event, identifies the handler endpoint by object identity and writes from its peer through the production bounded channel queue with kernel authority, so the bytes are readable on the exact endpoint the binder chose. The event carries no handles, so no user handle table or transfer authority is involved.
        """#)

        DocText(#"""
        This transport is deliberately nonblocking. A full queue or a closed peer consumes nothing and answers false, which the router already treats as a lane that could not take the exception before moving to the next lane. Scratch is needed only for the synchronous encode and copy; once the bytes are queued the faulting thread may sleep on the exchange without pinning the encoding storage. The cost is one bounded encode and one circular-buffer write, independent of unrelated channel history.
        """#)

        DocText(#"""
        Lock order is part of the transport contract. Memory-error termination holds the victim's process lock while writing so concurrent settlement cannot win first, and the channel lookup and pair locks therefore sit inside process locks. A channel owner must never invert that order. The kernel-event path can preserve it because its handle table is private scratch used only to satisfy the shared channel API; it never needs to enter the victim's handle-table serialization again.
        """#)
    }
}
