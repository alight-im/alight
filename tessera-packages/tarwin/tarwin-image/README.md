# tarwin-image

The kernel image (Tarwin §7.5) and kernel address randomization (§7.6).

| Target | What it holds |
| --- | --- |
| `TarwinImage` | Kernel-linkable, non-allocating. The kernel code model: per-architecture image region and its exactly 2^18 aligned positions; admission of a handed-off virtual and physical base; the image's own protection map (code R-X, read-only, relocated read-only, data RW, nothing W+X); the separately randomized startup ranges (direct map, allocator regions, per-CPU areas, kernel stacks) with unbiased draws; admission of the handed-off placement (`admitKernelPlacement`); and `KernelBootTables`, the architecture-neutral builder of the kernel's first translation tables. `KernelBootTables` continues past its pool in frames the kernel's page allocator supplies, reached through the direct map (decision IM-019). |
| `TarwinImageLink` | Hosted. `linkKernelImage` converts the kernel's static position-independent link into the unsigned Tessera-profile image of profile `kernel`: refuses every relocation that is not relative, removes the dynamic-loader apparatus, emits page-separated segments, a RELR `.tirload` relative table, the Tessera notes and the BLAKE3 build identifier, and proves the result against `TarwinLoader`. |
| `tarwin-image-link` | Command-line front end used by the kernel composition (`tessera/build/tarwin-kernel`). `--role <kernel\|system-executable\|system-framework\|driver>` links the other images of a boot set (decision IM-009). |
| `tarwin-image-sign` | Signs a linked image without holding a key (decision IM-010): `message <arch> <role> <unsigned> <chain> <message-out>` writes what must be signed; `attach <arch> <role> <unsigned> <chain> <ed25519-signature> <mldsa65-signature> <signed-out>` verifies the hybrid proof over the prepared message against the chain's leaf keys, refusing a signature no consumer could ever admit, and writes the signed image. `prepareImageSignature` likewise refuses a chain whose leaf certificates are not strict X.509 or whose public keys do not match their algorithm, since nothing signed by them could verify. |
| `tarwin-image-stage` | Host tool: stages a kernel image as `tarboot` hands it over (tarboot's inspector, placement draw and installer, a TBIB, and entry code that sets up the §6.6 entry state) into one memory image an emulator loads. Both unsigned bring-up images and signed production artifacts are accepted; a signed image is staged only after its structure, signing identifier, transcript and hybrid proof verify against the leaf keys of the chain it carries, while chain enrollment remains the platform boot chain's separate decision. `tarwin-image-stage <aarch64\|x64\|rv64> <kernel-image> <memory-image> --load <address> --ram <start>:<bytes> [--seed <128 hex digits>] [--firmware-table <address>] [--machine-entry] [--panic-record <bytes>] [--machine-reset <address>] [--machine-clint <address>]`. The memory map it publishes reserves the staging pages and the kernel's placement and marks the block, the map and the boot set by kind, as tarboot's does (decision IM-019). `--panic-record` reserves that many bytes at the end of RAM as the map's panic-record extent (§28.4), outside everything the tool loads, so an emulator's reset leaves it as the kernel wrote it. `--machine-reset` (rv64 with `--machine-entry`) makes the M-mode entry code answer the SBI system-reset call through a SiFive test finisher at that address (decision IM-023). `--machine-clint` (rv64 with `--machine-entry`) makes it answer SBI HSM as well: every hart but hart 0 waits, stopped, until the kernel's `hart_start` wakes it through its `msip` in the CLINT at that address (`MachineFirmware.swift`, decision IM-040). |

The producer is checked against both consumers: tarboot's `inspectUnsignedELF` / `inspectELF` / `installKernelImage` and the kernel loader's `inspectUnsignedArtifact` / `inspectSigningCandidate`.

```
nice -n 10 swift test -j 2 --filter TarwinImageTests
nice -n 10 swift test -j 2 --filter TarwinImageLinkTests
```

The suites print their benchmarks (startup draws, half-million-slot link).
Decisions: IM-001 onward in `../docs/decisions.md`.
