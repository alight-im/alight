# Security execution probe

Makes the attacks of the "Security" suite of Tarwin.md section 34.1 against
the live protections of a bare-metal QEMU guest on aarch64, x64 and rv64,
and edits the page tables the hardware is walking through the kernel's own
gated writer (section 25.2).

    ./run.sh                 # all three ISAs
    ./run.sh aarch64         # one ISA
    CAPTURE_DIR=out ./run.sh # also keep security-<isa>.capture

It needs `swiftc`, `clang`, `ld.lld` and `qemu-system-<isa>` on `PATH`.

## What runs

The guest links the real `TarwinSecurity` module, compiled freestanding with
Embedded Swift. `Probe.swift` builds a four-level address space (16 KiB
pages on aarch64, 4 KiB elsewhere) in which code is read-execute, constants
read-only, data read-write, page tables read-only to the kernel, and two
pages belong to user space. `Boot-<isa>.S` turns translation and the
section 25.2 controls on, makes each access an attacker would make, and
records the exception it raises.

| Suite | Cases |
| --- | --- |
| `security-user-memory` | kernel read, write and execution of a user page refused; `UserCopyGate` copies in both directions inside its window; the window is closed afterwards; a fault inside the window is contained and leaves it closed |
| `security-return` | a normal return completes; a return address overwritten on the stack never reaches the gadget |
| `security-indirect` | an indirect call to a function entry completes; an indirect branch into the middle of a function is refused |
| `security-code-pointer` | a signed stored pointer authenticates and is called; the same pointer moved to another slot, used under another type tag, or stored unsigned is refused |
| `security-stack` | the kernel's guard installs once from an entropy draw; a protected frame within bounds returns; one overrun by a word reaches the kernel's `__stack_chk_fail` before it returns; later frames are unaffected |
| `security-gated-writer` | a direct store to a page table is refused; `GatedWriter.writePageTableEntry` refuses writable-and-executable, a writable mapping of code, kernel data, kernel code or a page table mapped to user, a table pointer naming a data page, and (aarch64) a kernel-executable user page; a valid entry is stored through the alias and the hardware walks it; the alias is unmapped again after the write; removal is walked too |

A passing case prints `suite<TAB>case<TAB>outcome`; a failing one prints
`FAIL suite case` with the trap's cause and address, and the run fails. A
case the machine cannot run prints `not-run<TAB>suite<TAB>case<TAB>reason`
and is never counted as passing.

| ISA | Controls armed | Not run |
| --- | --- | --- |
| aarch64 | PAN, WXN, PAC (instruction key A), BTI on guarded pages | — |
| x64 | SMEP, SMAP, CR0.WP, NX | forged return (shadow stacks), mid-function branch (indirect branch tracking), code-pointer substitution |
| rv64 | `sstatus.SUM` clear, Sv48 permissions | forged return (Zicfiss), mid-function branch (Zicfilp), code-pointer substitution |

## Limits

- The return, indirect-branch and code-pointer attacks are observed on
  aarch64 only. QEMU's emulated x64 CPU has no CET and its rv64 CPU has no
  Zicfiss or Zicfilp, so the probe carries no code for them; those rows
  need hardware or an emulator that has the features.
- `security-stack` links the kernel's stack-protector runtime and compiles
  `TarwinSecurity` and the overrun frame with the protector on. The failure
  entry `tarwin_stack_check_failed` is the harness's (it records and
  abandons the frame), not the panic package's. On rv64 the guard is drawn
  from the timer because the guest has no entropy source, so that row says
  nothing about the guard's unpredictability there.
- The speculative-execution suites of section 34.1 are per CPU model and
  cannot be observed under emulation. `../SpeculationExecutionProbe` runs
  the bounds-check-bypass one on an x64 host's own CPU.
- The guest is not the kernel. Its tables, trap handlers and identity
  mapping are the harness's; what is under test is `GatedWriter`,
  `UserCopyGate`, the entry validation, and the hardware controls
  themselves. The kernel's own boot path arming the same controls is the
  architecture packages' evidence, not this probe's.
- The alias slot's own leaf table stays writable to the guest, standing in
  for the per-CPU slot the architecture's gate primitive owns.
- Rows are development evidence. They are not acceptance records for the
  `security.*` cases of the conformance catalog.
