import DocKit

/// Landed Tarwin evidence supplement for 17966–17985.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 2336-2406.
/// The markdown original remains the canonical ledger until the DocKit pipeline
/// renders this tree end-to-end; do not delete it yet.
@DocPage(title: "Tarwin coverage sequences 17966–17985", path: "tarwin/coverage/sequences-17966-17985")
enum CoverageSequence17966To17985 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Landed evidence supplement: sequences 17966–17985").docHeading(1).tocID("landed-evidence-supplement-sequences-17966-17985")

        DocText(#"""
        The table above remains the milestone summary; this supplement records the Tarwin implementation evidence landed after the previous audit fold without changing the release-blocked status.
        """#)

        DocText(#"""
        Boot, machines and conformance gates: the SoC boot chain now boots with a platform-shaped memory inventory: the QEMU SoC chain describes RAM as more than 64 contiguous banks rather than one large reg entry, and the raw-payload memory-map scratch is sized from the discovered inventory instead of a fixed small machine shape, so every boot exercises the inventory shape real platforms produce. The root platform gate wires the kernel-profile preflight checker suite in beside the firmware and stage-0 suites: the checker accepts exactly kernel/tessera modules with nounwind native bodies, non-empty instructions and the feature-free base bodies of assembly variant sets, refusing wrong profiles, platforms, module names and degenerate bodies. The x64 supervisor protection-key probe executes real keyed supervisor leaves, IA32_PKRS writes and the production x64 exception-entry and frame-return objects in QEMU, measuring write-disable and access-disable enforcement plus the exact gated-writer key-opening shape. The Metal guest-relay conformance script now requires positive evidence rather than exit status alone: the pixel-exact pass line of both operations and the guest-relay device line must be present in the captured transcript, and no line may report the run NOT VERIFIED, so a boot that exits zero without relaying both passes fails exactly as a refused run does. The mirror-discovery packaging fixtures are built from real linked kernel images, because metadata derivation reads the kernel architecture from the kernel members and the discovery chain cannot be exercised with placeholder bytes.
        """#).docListItem()

        DocText(#"""
        Execution, security and control-flow integrity: aarch64 user-process key material becomes process state only as one nonzero ten-word bank (SE-092): generation writes the five pairs into the caller-pinned bank and proves at least one word nonzero before the child may be claimed, and the canonical `ArmProcessKeys.bindUserFrame` repeats the owning-process, pinned-root, runnable-thread, dispatch-gate and live-generation proofs before writing only the pinned bank's kernel address into the frame, never key material. The hosted Mach message transport now sends complex send-once replies: port and out-of-line-memory descriptors travel in the same order the receiver adopts them, local validation of an answer never spends the right before Mach is invoked, and a failed answer, cancellation or destruction still releases the right exactly once even under concurrent attempts. Debug-image memory-map validation accepts a region ending exactly at the top of the address space without overflowing its end arithmetic, while one byte further remains no memory map.
        """#).docListItem()

        DocText(#"""
        Storage, packaging, drivers and release tooling: TarwinArchive now serves the PAX extended-header and GNU long-name extensions rather than refusing the archives default writer formats produce: a per-file `x` entry's records are validated exactly and its `path`, `linkpath` and `size` override the header's name, link target and length for the one entry that follows, a GNU.sparse keyword rejects the mount because it changes how the file's bytes are laid out, a global `g` entry is consumed and ignored, GNU `L`/`K` entries supply long names and link targets, and the size field accepts positive base-256 binary big-endian when its first byte's high bit is set. The tvgpu hosted Metal machine proves exact power-loss failure ownership both for a ringed command the pump never consumed — one failure receipt with the command's exact identity, one interrupt edge, untouched target bytes, a faulting doorbell and wire-visible quarantine — and for a rendered-but-unreleased frame, where the exact failure follows the published rendered receipt in FIFO order while the command ringed behind the terminal frame never executes or produces a receipt. Release automation refuses releases of commits outside the mainline: `check_release_commit.sh` answers reachability through GitHub's compare endpoint, accepting identical or ahead and refusing behind or diverged, retrying once and failing closed when the API cannot answer, wired into both the plan job before the build matrix and the publication re-check beside the tag. These remain host, emulator, compile-gate and release-tooling development evidence, not release acceptance evidence.
        """#).docListItem()
    }
}
