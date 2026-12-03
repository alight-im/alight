# System calls from a user process, on a target

`sh run.sh` builds and runs the probe on QEMU for aarch64, x64 and rv64
(`sh run.sh rv64` for one). It needs `swiftc` with the Embedded standard
libraries, `clang`, `ld.lld`, `llvm-objcopy` and the three
`qemu-system-*` emulators on PATH.

Each image is two programs. The kernel half runs privileged with
translation on and holds a real handle table with one object. The process
half is linked alone, mapped for the unprivileged mode and entered there.
It makes system calls with the architecture's instruction (`svc #0`,
`syscall`, `ecall`), and each one goes through the package's trap decoder
(`Arm64Trap`, `X64Trap`, `Rv64Trap`), `dispatchCall` and the `HandleCalls`
provider; user memory is reached only through `UserCopy` over the
architecture's unprivileged accessors.

The process checks, and the kernel confirms from its own state:

- Handle.duplicate, replace, info, close and closeMany return what the
  handle table holds, in the result registers of Tarwin §10.2.
- Every register that carries no result comes back unchanged, vector and
  floating-point registers included.
- A buffer address the process may not use is InvalidArgument (§10.3):
  an unmapped address in the user range faults inside the accessor and is
  recovered; the kernel's own memory is refused by the unprivileged access
  on aarch64 and by the range check on x64 and rv64.
- A number with no call, and a call this composition does not serve, are
  NotSupported.
- The system-call instruction outside LibTessera's recorded code range
  ends the process (§10.1) and never returns to it.

What it is not: the boot code, page tables, trap vectors and accessors under
`boot/` are the probe's own, not `tarwin-arch-*`; only the handle calls are
served; there is one process, one CPU and no interrupts.

On x64 compiled kernel code uses the SSE registers, so the probe's entry
saves and restores them (`fxsave64`). A kernel entry that does not would
break the register rule above; the probe fails that way without it.
