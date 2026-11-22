# tarboot raw payload for SoC boot chains

`tarboot` for SoC boot chains (Tarwin.md sections 5.2 and 6.2): a flat image
the chain loads as a signed payload and enters with a device tree. The boot
logic is the `Tarboot` library; this folder holds what makes it a program.

- `aarch64/Entry.S`, `aarch64/payload.ld`: image header, reset path, register
  and device access, kernel entry (decision BO-055).
- `aarch64/Main.swift`: the boot sequence, start to section 6.6 transfer.
- `Console.swift`, `Runtime.swift`: PL011 console; the few C symbols Embedded
  Swift expects.
- `build.sh <aarch64> <output directory>`: builds `tarboot.img`.
- `qemu/run.sh`: boots the image on QEMU `virt` at EL2 against swtpm, with
  `qemu/soc_chain.py` playing the SoC chain and the factory (decisions
  BO-051, BO-053, BO-054).

What the chain must provide is listed in decisions BO-051 (boot sets and
devices in the tree), BO-053 (platform declarations) and BO-054 (TPM NV
indices).
