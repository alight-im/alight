import DocKit

/// Conceptual documentation for x64 exception entry, trap frames and the
/// user-resume proof boundary.
@DocPage(title: "x64 trap frames and user resume", path: "tarwin/arch-x64/trap-frames")
enum X64TrapFrameGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Every exception, interrupt and system call entering the x64 kernel arrives on one architectural frame layout. The privileged entry assembly saves the interrupted integer registers, the instruction pointer, flags, segments, vector evidence and the ordinary vector state in a pinned, 64-byte-aligned allocation whose byte offsets are `X64TrapLayout`. The Swift half of the port then treats that memory as evidence under discipline: `X64TrapFrame` is a bounded, non-copyable view over storage the interrupted thread or stop path owns, and every mutation the kernel may perform is a named, validated operation rather than a raw frame write. The frame is where the architecture boundary is exact, so it is also where fail-closed validation belongs.
        """#)

        DocText("Immutable by default, narrow by design").docHeading(1).tocID("narrow-mutation")

        DocText(#"""
        Synchronous dispatch may update only the four published system-call result registers. Everything else a kernel might want to change is a deliberate repair path with its own proof obligations: the debugger's stopped-frame register, program-counter, stack-pointer and flag writes each validate the canonical half appropriate to the frame's privilege, and the native-probe recovery redirect replaces the interrupted program counter only through a dispatcher-proved recovery value whose landing pad is already canonical kernel text. There is no general frame-writing primitive, because the frame is the machine state user or interrupted kernel code resumes with; the absence of a general writer is the protection.
        """#)

        DocText(#"""
        The debugger's flag write illustrates the shape. Only the arithmetic condition bits, trap, interrupt-enable, direction and resume flags are writable, because they are legitimate user or stopped-machine state. IOPL, nested-task, virtual-8086 mode and the processor's reporting bits are the frame's protection shape and must remain exactly as the exception saved them; a write attempting to alter them is refused before touching the frame. Arming the trap flag for a single step is then a debugger operation, never a privilege escalation path.
        """#)

        DocText("Resume is the proof boundary").docHeading(1).tocID("resume-boundary")

        DocText(#"""
        `canResumeUser` is the point after which ring three executes, so it proves every fixed architectural fact the return depends on: the frame came from user mode, both segment selectors are ring-three selectors, the fixed-one flag bit is set, and the instruction pointer and stack pointer are canonical user-half addresses. It also proves the flag protection shape exactly: IOPL clear, nested-task clear and virtual-8086 mode clear. A nonzero IOPL would bypass the entire I/O permission bitmap and hand ring three control of the interrupt flag through POPF, so the bitmap machinery of the port-access subsystem is only as strong as this check. Entry captures flags the hardware itself constrained, but a frame that was repaired or reconstructed must not carry ring-zero execution state back to user mode.
        """#)

        DocText(#"""
        The validation is deliberately bounded in what it claims. It proves frame encoding; it does not prove process memory, authority, CET user state or image integrity. Those are the obligations of the memory manager, the scheduler and the loader, each at its own boundary. Keeping the frame proof architectural is what lets every caller rely on it without re-litigating composition policy.
        """#)

        DocText("FRED and legacy delivery share one frame").docHeading(1).tocID("fred")

        DocText(#"""
        x64 is mid-transition between legacy IDT plus SYSCALL delivery and FRED's uniform event delivery. The frame carries the delivery evidence either way: legacy frames expose vector, error code and CR2 in fixed words, while FRED frames additionally carry the complete SS/event-information word, the event data and the CS/auxiliary state needed for a matching ERETU or ERETS transition. A kernel recovery redirect clears the FRED wait-for-ENDBRANCH auxiliary bit because the interrupted control-flow expectation belongs to the trapping instruction stream, not to the recovery landing pad. Legacy delivery has no such word; the distinction is architectural, not a compatibility convenience.
        """#)

        DocText(#"""
        Control-flow state travels with the frame in the same discipline. IA32_U_CET and IA32_PL3_SSP are captured on ring-three entry and restored before that thread returns, and the first-use vector evidence of a user device-not-available trap is copied out of the per-CPU IA32_XFD_ERR MSR before dispatch so a later trap cannot overwrite it. Replacing a stopped user thread's control-flow state is narrower than a raw write: reserved bits and the WRSS, legacy-interworking and NOTRACK architectural bypasses are refused, as are null, misaligned, kernel-half and noncanonical shadow-stack pointers.
        """#)

        DocText(#"""
        Host tests cover debugger writes that keep frames resumable, refusals of noncanonical or wrong-half repair addresses, the protection-shape proof at resume, FRED event decoding, syscall-result register discipline and the control-flow replacement refusals. They are behavioral evidence for the frame algebra. The exact timing and stack switching of the entry path itself is assembly evidence exercised by the exception-vector, system-call-entry, speculation and preemption probes on QEMU.
        """#)
    }
}
