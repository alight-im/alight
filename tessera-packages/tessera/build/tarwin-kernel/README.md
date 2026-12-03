# tarwin-kernel

The composition that links the `tarwin-*` packages into one bootable kernel
image per architecture (Tarwin §7.5), and the kernel's bootstrap from the
§6.6 entry state to its randomized virtual base (§7.6, §13.14).

| File | What it holds |
| --- | --- |
| `build-kernel.sh` | Compiles every kernel package as Embedded Swift (`-no-allocations`) for `aarch64`, `x64` or `rv64`, assembles the architecture package's entry, links position independent with `kernel.ld`, checks the link's stack depth and converts the link with `tarwin-image-link` into the unsigned kernel image. Refuses an image whose physical-stage code reaches data through the global offset table. |
| `stack-depth-{aarch64,x64,rv64}.annotations` | The composition's stack facts for the §8.3 check `build-kernel.sh` runs on the linked image with the architecture package's `tarwin-stack-depth-<arch>` (`TARWIN-K0002`): what the first thread's entry routine calls and, on x64 and rv64, the stated bound of the memory package's recursive tree inserts. The build fails when a call path needs more than 80% of a kernel stack (32 KiB on aarch64, 24 KiB on x64 and rv64), or cannot be bounded. |
| `kernel.ld` | The kernel link: the Tessera section inventory in page-separated protection classes, the image boundary symbols, and the storage the bootstrap uses before any allocator exists (table pool, boot record, boot processor block, first contexts and stacks). |
| `Sources/TarwinKernel/Bootstrap.swift` | The bootstrap stages. Physical: decode the TBIB, check the train, admit the placement, seed the stack guard, build the image's tables and the transition window, enable translation, switch to the first thread. Virtual: draw the four startup ranges, map the direct map, drop the transition window, install traps, then run the memory stage and continue on the placed stack. |
| `Sources/TarwinKernel/MemoryStage.swift` | The memory stage: the TBIB memory map validated and carved into the page allocator (`PerCPUBuddySet`), the kernel half's regions recorded (`KernelAddressLayout`), and the first thread's stack, the boot processor's exception stack (`KernelStackTable`, guard pages unmapped) and its control block placed in the randomized kernel-stacks and per-CPU ranges on frames from the allocator. |
| `Sources/TarwinKernel/Arch{Aarch64,X64,Rv64}.swift` | Table encodings, translation enabling, first context, trap installation and exception dispatch, each through its architecture package. |
| `Sources/TarwinKernel/ImageBoundaries.swift`, `BootRecord.swift`, `Memory.swift` | Linker boundaries and offset-table rebasing; the record handed between stages; the freestanding memory primitives the compiler calls. |
| `boot-check.sh` | Stages an image with `tarwin-image-stage` and boots it under QEMU; passes when the kernel publishes the memory stage without taking an exception. |

```
./build-kernel.sh <aarch64|x64|rv64> <output-directory> [train Y.M.W]
./boot-check.sh   <aarch64|x64|rv64> <output-directory> [seed]
```

`boot-check.sh` needs QEMU 10.1 or later on `PATH`.

## Forward-edge protection

Every module is compiled with the architecture's landing pads (Tarwin
§13.14): `endbr64` on x64 (`-fcf-protection=branch`, with switch jump tables
off because the entry turns indirect-branch tracking on without NOTRACK),
`bti` on aarch64 (`-mbranch-protection=bti`) and Zicfilp `lpad` on rv64.
`tarwin-image-link --landing-pads required` proves that every code pointer
the image stores names a landing pad, except the two it never branches to
(the trap entry the processor reaches by exception and the code boundary); the build refuses an x64 image holding a NOTRACK
branch. Enforcement: the x64 entry sets IA32_S_CET.ENDBR_EN where CPUID
enumerates IBT; aarch64 maps kernel code as guarded pages under the entry
shim's SCTLR_EL2.BT; on rv64 the handoff enables supervisor landing pads
(menvcfg.LPE; `tarwin-image-stage --machine-entry` does so for QEMU).

## State

All three architectures build. Under QEMU 10.1 `-cpu max`, rv64 and aarch64
reach the memory stage: running at the drawn virtual base on the
kernel's own tables with the image's four protections, direct map mapped
non-executable at its drawn base, transition window dropped, trap vectors
installed, physical memory handed to the page allocator, and the first
thread running on a guarded stack in the randomized kernel-stacks range
with the boot processor's control block in the randomized per-CPU range.

x64 runs the same path up to trap installation, where the architecture
package's speculation admission decides whether the processor is supported
(§5.1). QEMU's emulated processors enumerate no IBRS, so the kernel refuses
them and stays at the virtual stage; `boot-check.sh x64` passes only on a
processor the admission accepts (for example under KVM on a host with
enhanced IBRS). With the admission answered by hand the x64 image reaches
the established stage under the same emulator.

What is not composed yet:

- `TarwinHV`, `TarwinProbe` and `TarwinNet` do not compile in the kernel
  profile (`-no-allocations`); the build fails on them unless
  `TARWIN_KERNEL_PARTIAL=1`, which links without them and lists them in
  `tarwin-kernel-<arch>.excluded`.
- After the memory stage the boot processor idles: the kernel heap, the
  scheduler, secondary processors and `tessera.init` launch are not wired,
  and the memory structures are sized for the one processor that runs.
- Kernel stacks have no shadow-stack storage mapped: supervisor shadow
  stacks (GCS, CET, Zicfiss) are not enabled over the placed stacks.
  Any exception taken is classified by the architecture package and halts.
- x64 supervisor shadow stacks are not activated: the architecture
  package's `tarwin_x64_activate_shadow_stack` is not called on the
  kernel's tables yet.

Decisions: IM-011 to IM-019 in `../../../tarwin/docs/decisions.md`.
