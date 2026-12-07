import DocKit

/// Operator and validation contract converted from `tessera-packages/tarwin/tarwin-syscall/tests/UserTrapProbe/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit markdown nodes and
/// represents lower-level headings as typed DocKit headings. The first markdown heading is represented by the
/// page title. No source statement is intentionally summarised or dropped. The markdown original is retained as
/// source evidence while the remaining package-owned markdown inventory is reconciled.
@DocPage(title: "System calls from a user process, on a target", path: "tarwin/validation/user-trap-probe")
enum UserTrapProbeValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        `sh run.sh` builds and runs the probe on QEMU for aarch64, x64 and rv64
        (`sh run.sh rv64` for one). It needs `swiftc` with the Embedded standard
        libraries, `clang`, `ld.lld`, `llvm-objcopy` and the three
        `qemu-system-*` emulators on PATH.

        Each image is two programs. The kernel half runs privileged with
        translation on and holds the storage of the kernel's object space
        (`KernelObjectSpace`: read epoch, event pool, wait tables), one process's
        handle table with one object, and the kernel side of the namespace boundary. The process
        half is linked alone, mapped for the unprivileged mode and entered there.
        It makes system calls with the architecture's instruction (`svc #0`,
        `syscall`, `ecall`), and each one goes through the exact dispatch module's
        trap decoder (`dispatchExactArm64EL0`, `dispatchExactX64Syscall`,
        `dispatchExactRv64EL0`), `dispatchExactCall` and the providers a kernel
        composes: `HandleCalls`, `EventCalls`, `ObjectWaitCalls`, `WaitCalls`
        and `NamespaceCalls`, joined by `CallProviderRouter` inside one
        `UserCopyProvider`. User memory is reached only through `UserCopy` over
        `ArchUserCopy` (`tarwin-syscall/arch-copy`), which is the architecture
        package's unprivileged copy routines (`tarwin-arch-*`, `UserCopy.swift` and
        the copy routines of its `Entry.S`); a fault inside one is resumed at the
        address `ArchUserCopyFaults` answers for it. The handle, event and wait providers
        run over the package's own `KernelCallContext` (`TarwinCallKernel`); the
        probe supplies only the machine under it (`ProbeMachine`). All of it is
        compiled with allocation forbidden, as a kernel compiles it. At the end the
        kernel half checks that every event slot came back to the pool through the
        read epoch.

        The process checks, and the kernel confirms from its own state:

        - Handle.duplicate, replace, info, close and closeMany return what the
          handle table holds, in the result registers of Tarwin §10.2.
        - Every register that carries no result comes back unchanged, vector and
          floating-point registers included.
        - A buffer address the process may not use is InvalidArgument (§10.3):
          an unmapped address in the user range faults inside the accessor and is
          recovered; the kernel's own memory is refused by the unprivileged access
          on aarch64 and by the range check on x64 and rv64.
        - Event.create, EventPair.create, Object.signal and Object.wait (§9.6): a
          wait returns the signal word at once when its mask is already satisfied
          and Timeout when the deadline has passed; an EventPair end signals its
          peer; closing an end's last handle asserts PEER_CLOSED on the other end;
          a missing right, a wrong object kind, a kernel-owned signal and an empty
          mask are refused with their own codes.
        - Sync.wait32 and Sync.wake (§15.2) are entered from the process: a word
          that no longer holds the expected value is BadState, a passed deadline is
          Timeout, a wake with no waiter wakes none, and a word the process cannot
          read is InvalidArgument.
        - Node.rename has nine arguments, more than any of the three has argument
          registers. The last register carries the address of the remaining ones
          (§10.2 rule 2: two words on aarch64, four on x64, three on rv64). The
          kernel confirms every word arrived in its position, refuses a block in
          memory the process cannot read, and checks the arguments that came
          through the block like the others.
        - A number outside the train ABI is InvalidArgument, while an assigned call
          this composition does not serve is Unsupported.
        - The system-call instruction outside LibTessera's recorded code range
          ends the process (§10.1) and never returns to it.

        What it is not: the boot code, page tables and trap vectors under `boot/`
        are the probe's own, not `tarwin-arch-*` (the architecture's `Entry.S` is
        linked for its copy routines only, and the kernel entry points it names are
        stubs that fail the probe); there is one process with one thread, one CPU, no
        interrupts and no timer, so no call ever sleeps: a wait that would block
        fails the probe. There is no Namespace service behind the boundary; the
        kernel half records what would be sent to it.

        On x64 compiled kernel code uses the SSE registers, so the probe's entry
        saves and restores them (`fxsave64`). A kernel entry that does not would
        break the register rule above; the probe fails that way without it.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
