import DocKit

/// Conceptual documentation for joining architecture trap frames to canonical
/// exception register evidence.
@DocPage(title: "Exception register projection", path: "tarwin/task/exception-register-projection")
enum ExceptionRegisterProjectionGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        `LifecycleExceptionRegisterProjection` is the composition edge between private architecture trap storage and Tarwin's canonical exception register contract. Each architecture owns how entry assembly lays out its pinned frame; the task layer owns the stable section-11.4 word order that exception routing, channel serialization and crash reporting consume. The projection copies across that boundary once, so downstream code never depends on padding, kernel-only slots or the accidental order of one machine frame.
        """#)

        DocText("Exact per-architecture evidence").docHeading(1).tocID("exact-per-architecture-evidence")

        DocText(#"""
        aarch64 contributes x0 through x30, SP, ELR, SPSR, ESR, TPIDR, floating-point control/status, user GCS and the user permission-overlay word. x64 contributes the sixteen integer registers, RIP, flags, selectors, error/vector/fault-control words, user CET state, XFD evidence and FS base. rv64 contributes x1 through x31, sepc, sstatus, scause, stval, floating-point CSR and the user shadow-stack pointer. Kernel GCS/stack words and pointer-authentication key material are deliberately not exception payload. Lazy vector or SIMD bodies remain context-switch state rather than being copied as if they were fixed scalar evidence.
        """#)

        DocText(#"""
        x64 FS base is the one input not present in the interrupt allocation because the architecture saves it through the MSR/context-switch path. The projection therefore requires the exact thread FS base as separate machine evidence and refuses zero before writing output. On every ISA the canonical thread-pointer word must also match the admitted thread-control-block owner before evidence is copied; a frame for one generation is never republished as another thread's registers. This is narrower and safer than pretending an architecture frame carries a value it does not.
        """#)

        DocText("Write-nothing malformed evidence").docHeading(1).tocID("write-nothing-malformed-evidence")

        DocText(#"""
        The output must have exactly the canonical word count for the selected ISA, and the input must contain the architecture's whole trap allocation at that architecture's frame alignment (not merely word alignment). Every fallible fact is proved before the first output word is written, so malformed evidence cannot leave a half-canonical register image behind. Successful output can be sealed as `ExceptionRegisterSnapshot` or compared with trap dispatch's independent interrupted-PC and frame-pointer scalars before frame-backtrace capture reads user memory.
        """#)

        DocText("Composition boundary").docHeading(1).tocID("composition-boundary")

        DocText(#"""
        This package now composes `TarwinTaskCore` with the three architecture modules instead of leaving the canonical layout as host-only evidence. It still does not invent trap-entry ownership: assembly and architecture dispatch must pin the frame, classify the fault and supply the x64 FS-base evidence, while the IPC owner decides when to serialize an exception offer. The lifecycle projection supplies the exact copying and write-nothing rule those compositions must preserve.

        `capture` is the narrow production edge after copying: it validates frame shape and thread ownership before the first output mutation, projects into caller-pinned register storage, derives the interrupted PC and frame pointer from those same canonical words, and only then invokes frame-pointer capture. There is no second scalar or thread authority to disagree with the register payload. If machine evidence is malformed, capture returns nil before any output write or user memory read; after successful projection it preserves the core capture outcome exactly, including proved malformed-frame chains.

        `captureAndDeliver` places that projection behind process execution ownership. `ProcessExecutionLifecycle` first proves that the process is live, the generationed token names the trapping occupant and the thread is running; only then does the deferred evidence closure project the pinned architecture frame using the admitted thread's ISA and thread pointer. Invalid tokens therefore cause neither projection nor user-memory reads, while valid evidence enters the ordinary thread, process, ancestor-job and crash-handler lane order without a second scalar, ISA or ownership authority.
        """#)
    }
}
