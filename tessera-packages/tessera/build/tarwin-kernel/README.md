# tarwin-kernel

The composition that links the `tarwin-*` packages into one bootable kernel
image per architecture (Tarwin §7.5), and the kernel's bootstrap from the
§6.6 entry state to its randomized virtual base (§7.6, §13.14).

| File | What it holds |
| --- | --- |
| `build-kernel.sh` | Compiles every kernel package as Embedded Swift (`-no-allocations`) for `aarch64`, `x64` or `rv64`, assembles the architecture package's entry, links position independent with `kernel.ld`, checks the aarch64 link's stack depth and converts the link with `tarwin-image-link` into the unsigned kernel image. Refuses an image whose physical-stage code reaches data through the global offset table. |
| `stack-depth-aarch64.annotations` | The composition's stack facts for the §8.3 check `build-kernel.sh` runs on the linked aarch64 image with `tarwin-stack-depth-aarch64` (`TARWIN-K0002`): what the first thread's entry routine calls. The build fails when a call path needs more than 80% of a 32 KiB kernel stack, or cannot be bounded. x64 and rv64 images are not checked yet; the build says so. |
| `kernel.ld` | The kernel link: the Tessera section inventory in page-separated protection classes, the image boundary symbols, and the storage the bootstrap uses before any allocator exists (table pool, boot record, boot processor block, first contexts and stacks). |
| `Sources/TarwinKernel/Bootstrap.swift` | The two bootstrap stages. Physical: decode the TBIB, check the train, admit the placement, seed the stack guard, build the image's tables and the transition window, enable translation, switch to the first thread. Virtual: draw the four startup ranges, map the direct map, drop the transition window, install traps. |
| `Sources/TarwinKernel/Arch{Aarch64,X64,Rv64}.swift` | Table encodings, translation enabling, first context, trap installation and exception dispatch, each through its architecture package. |
| `Sources/TarwinKernel/ImageBoundaries.swift`, `BootRecord.swift`, `Memory.swift` | Linker boundaries and offset-table rebasing; the record handed between stages; the freestanding memory primitives the compiler calls. |
| `boot-check.sh` | Stages an image with `tarwin-image-stage` and boots it under QEMU; passes when the kernel publishes the established stage without taking an exception. |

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
reach the established stage: running at the drawn virtual base on the
kernel's own tables with the image's four protections, direct map mapped
non-executable at its drawn base, transition window dropped, trap vectors
installed.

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
- After the established stage the boot processor idles: the scheduler,
  allocator, secondary processors and `tessera.init` launch are not wired.
  Any exception taken is classified by the architecture package and halts.
- x64 supervisor shadow stacks are not activated: the architecture
  package's `tarwin_x64_activate_shadow_stack` is not called on the
  kernel's tables yet.

Decisions: IM-011 to IM-016 in `../../../tarwin/docs/decisions.md`.
