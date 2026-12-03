# tarboot raw payload for SoC boot chains

`tarboot` for SoC boot chains (Tarwin.md sections 5.2 and 6.2): a flat image
the chain loads as a signed payload and enters with a device tree. The boot
logic is the `Tarboot` library; this folder holds what makes it a program.

- `aarch64/Entry.S`, `aarch64/payload.ld`: image header, reset path, register
  and device access, kernel entry (decision BO-055).
- `aarch64/Main.swift`: the boot sequence, start to section 6.6 transfer.
- `Console.swift`, `Runtime.swift`: PL011 console; the few C symbols Embedded
  Swift expects.
- `build.sh <aarch64> <output directory>`: builds `tarboot.img`, for strict
  alignment: with the MMU off an unaligned access faults (decision BO-063).
- `qemu/run.sh`: boots the image on QEMU `virt` at EL2 against swtpm, with
  `qemu/soc_chain.py` playing the SoC chain and the factory (decisions
  BO-051, BO-053, BO-054).
- `qemu/boot.sh <work directory>`: packs and signs a complete section 6.3
  boot set and boots it through the image to `qemu/kernel`, a test kernel
  that reports the state it was entered in (decision BO-061). Passes when two
  boots reach `BOOT-TEST PASS` at different placements. Needs an OpenSSL with
  ML-DSA (`OPENSSL`).

- `qemu/slots.sh <work directory>`: section 6.5 on the machine. Boots sets
  for slot A, slot B and recovery through refusals and the restarts they
  cause (decision BO-062) and checks, per scenario, which set the kernel was
  entered from, the section 35 codes printed and the TPM's slot variable and
  anti-rollback counter afterwards.
- `qemu/tarwin.sh <work directory> <directory holding tarwin-kernel-aarch64.elf>`:
  boots the composed Tarwin kernel (`tessera/build/tarwin-kernel`) as the
  kernel of a signed set and reads the stage it reached from its boot record
  with `qemu/kernel_stage.py`, through the QEMU monitor (decision BO-065).
  Passes when two boots reach the established stage at different virtual
  bases. Needs QEMU 10.1 or later (`QEMU`), which that kernel requires.
- `qemu/common.sh`, `qemu/tpm.sh`: what `boot.sh` and `slots.sh` share
  (building and signing the sets; reaching the TPM between runs).

What the chain must provide is listed in decisions BO-051 (boot sets and
devices in the tree), BO-053 (platform declarations) and BO-054 (TPM NV
indices).
