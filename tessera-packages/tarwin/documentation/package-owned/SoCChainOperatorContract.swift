import DocKit

/// Operator and validation contract for tarboot's raw-payload SoC boot chains.
///
/// Converted from `tessera-packages/tarwin/tarboot/soc/README.md`. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
/// The conversion preserves the source prose, tables, links and command
/// blocks as DocKit markdown nodes, represents lower-level headings as typed DocKit headings and
/// represents the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped.
@DocPage(title: "tarboot raw payload for SoC boot chains", path: "tarwin/boot/soc-chain-operator-contract")
enum SoCChainOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        `tarboot` for SoC boot chains (Tarwin.md sections 5.2 and 6.2): a flat image
        the chain loads as a signed payload and enters with a device tree. The boot
        logic is the `Tarboot` library; this folder holds what makes it a program.

        - `Boot.swift`: the boot sequence, start to section 6.6 transfer, the same
          for every architecture. The kernel is handed a copy of the chain's device
          tree with the boot set's overlays merged (section 6.3, decision BO-070).
        - `rv64/Integrity.S`: what a hart can tell about landing pads and shadow
          stacks in supervisor mode (section 5.1, decision BO-076); also assembled
          into the UEFI application.
        - `aarch64/`, `rv64/`: `Entry.S` and `payload.ld` (image header, reset path,
          register and device access, kernel entry; decisions BO-055, BO-068) and
          `Main.swift` (processor admission, the hold on the other processors, the
          restart and the kernel entry of that architecture). The aarch64 image is
          entered at EL2; the rv64 image in HS-mode by SBI firmware.
        - `RootOfTrust.swift`: the root of trust the device tree names, a TPM 2.0
          behind a TIS window or a SoC secure element implementing DICE behind its
          mailbox (`tarwin,secure-element`; decision BO-080), and what the sequence
          asks of either: entropy, the protected slot state, the anti-rollback
          floor, the measurement. The element path is tested on the hosted
          machine's secure element (`../tests/SecureElement`); QEMU has no such
          part, so `qemu/` boots the TPM path.
        - `Console.swift`, `Runtime.swift`: PL011 or 16550 console and the TPM's
          memory-mapped FIFO window; the few C symbols Embedded Swift expects.
        - `build.sh <aarch64|rv64> <output directory>`: builds `tarboot.img`, for
          strict alignment: with the MMU off an unaligned access faults (decision
          BO-063).
          The rv64 image carries landing pads, so a chain may enter it with them
          enforced in supervisor mode; `rv64/landing-pads.sh` fails the build when
          a code address the image stores is not one (decision BO-079).
        - `qemu/run.sh`: boots the image on QEMU `virt` against swtpm (aarch64 at
          EL2; with `TARBOOT_ARCH=rv64` the rv64 image after SBI firmware, QEMU
          10.1 or later; `TARBOOT_SBI` names the firmware image, which has to grant
          landing pads and shadow stacks to supervisor mode, as OpenSBI does from
          1.7, or tarboot refuses the machine, decision BO-076), with `qemu/soc_chain.py` playing the SoC chain and the
          factory (decisions BO-051, BO-053, BO-054, BO-068). The chain describes
          RAM as more than 64 contiguous banks rather than QEMU's one large reg
          entry, so every boot exercises a platform-shaped memory inventory.
          `boot.sh`, `slots.sh` and `tarwin.sh` follow `TARBOOT_ARCH`.
        - `qemu/boot.sh <work directory>`: packs and signs a complete section 6.3
          boot set and boots it through the image to `qemu/kernel`, a test kernel
          that reports the state it was entered in (decision BO-061). Passes when two
          boots reach `BOOT-TEST PASS` at different placements and a third, of a set
          flagged `debug` on a chain in developer mode, reports both in the security
          state with developer mode measured (decision BO-077). Needs an OpenSSL with
          ML-DSA (`OPENSSL`). The set carries a device-tree overlay
          (`qemu/overlay.py`); the test kernel requires the node it adds in the tree
          it is handed (decision BO-070). It also reads PCR 8 and PCR 9 from the TPM
          and requires what the event log it was handed replays to (decision BO-075).
          On rv64 a further boot enters the image behind `qemu/integrity-stage.S`,
          a chain stage that has firmware switch landing pads and shadow stacks on
          for supervisor mode first (`TARBOOT_INTEGRITY=in-force` of `run.sh`); the
          test kernel has to be entered with both enforced, and with neither on the
          boots before (decision BO-079). The chain reserves a panic record region
          (`TARBOOT_PANIC_RECORD=none` of `run.sh` leaves it out); a last pair of
          boots has the test kernel commit a record there and reset the machine
          (`TARBOOT_PANIC_RESET=1`), and the boot after has to be handed that record
          intact, then one without the region has to be handed none (decision
          BO-081). The chain also declares a framebuffer in reserved memory;
          the test kernel requires the mode the block describes and draws to it,
          and a boot whose chain declares it in usable memory
          (`TARBOOT_FRAMEBUFFER=unreserved`; `none` leaves it out) has to be told
          of none (decision BO-082). A last boot is on a chain that declares the
          set's root as the root the device's owner enrolled (`TARBOOT_ROOT=platform`
          of `run.sh`), and has to report a standard installation (decision BO-077).

        - `qemu/slots.sh <work directory>`: section 6.5 on the machine. Boots sets
          for slot A, slot B and recovery through refusals and the restarts they
          cause (decision BO-062) and checks, per scenario, which set the kernel was
          entered from, the section 35 codes printed and the TPM's slot variable and
          anti-rollback counter afterwards. One scenario has the chain declare the
          recovery key combination held (decision BO-078).
        - `qemu/tarwin.sh <work directory> <directory holding tarwin-kernel-<arch>.elf>`:
          boots the composed Tarwin kernel (`tessera/build/tarwin-kernel`) as the
          kernel of a signed set and reads the stage it reached from its boot record
          with `qemu/kernel_stage.py`, through the QEMU monitor (decision BO-065).
          Passes when two boots reach the established stage or a later one at
          different virtual bases. Needs QEMU 10.1 or later (`QEMU`), which that kernel requires.
        - `qemu/common.sh`, `qemu/tpm.sh`: what `boot.sh` and `slots.sh` share
          (building and signing the sets; reaching the TPM between runs). With
          `TARBOOT_ARCH=x64`, common.sh builds no raw payload — x64 is the UEFI
          chain — but does build the same boot-path test kernel and set members
          (decision BO-093).

        What the chain must provide is listed in decisions BO-051 (boot sets and
        devices in the tree), BO-053 (platform declarations) and BO-054 (TPM NV
        indices). What it may provide: the memory it keeps across a warm reset for
        the kernel's panic record, as the `/reserved-memory` child compatible with
        `tarwin,panic-record` (decision BO-081). And the display it left
        configured, as a `simple-framebuffer` node under `/chosen` or the root whose
        memory the tree keeps out of usable memory (decision BO-082).
        """#)

        // tarwin-operator-conversion-source-end
    }
}
