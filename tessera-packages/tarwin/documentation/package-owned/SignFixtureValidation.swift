import DocKit

/// Package-owned operator contract for the disposable QEMU signing fixture used by boot validation.
///
/// Converted from `tessera-packages/tarwin/tarwin-loader/SIGN-FIXTURE.md`. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
/// The conversion preserves the source prose, tables, links and command
/// blocks as DocKit markdown nodes, represents lower-level headings as typed DocKit headings and
/// represents the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped.
@DocPage(title: "Disposable QEMU signing fixture", path: "tarwin/validation/qemu-signing-fixture")
enum SignFixtureValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Build `swift build -c release --product sign-fixture` on the Mac. The tool runs the `openssl` named by the `OPENSSL` environment variable, or the first one on `PATH` (tested with OpenSSL 3.6.5). Use only for the development W0 debug standard-installation emulator. No production keys, system trust store, release policy, or guest entry are involved. Commands never overwrite an output.

        ```sh
        umask 077
        work=$(mktemp -d)
        trap 'rm -rf "$work"' EXIT
        sign-fixture init "$work/QEMU-ONLY"
        sign-fixture enroll "$work/QEMU-ONLY" "$work/public-enrollment"
        sign-fixture sign-image "$work/QEMU-ONLY" aarch64 26.11.1 26.11.2 unsigned.elf "$work/kernel.elf"
        sign-fixture verify-image "$work/QEMU-ONLY" aarch64 26.11.1 26.11.2 "$work/kernel.elf"
        # Package the signed kernel.elf into BOOT.TIR, then sign that exact archive.
        sign-fixture sign-set "$work/QEMU-ONLY" BOOT.TIR "$work/BOOT.SIG"
        sign-fixture verify-set "$work/QEMU-ONLY" BOOT.TIR "$work/BOOT.SIG"
        ```

        The signer creates a disposable two-day CA (its private key is discarded) and two one-day leaves. Verifiers need only the independently provisioned three public PEM certificates. Never copy the signing directory to the ESP. Native signing accepts only the relocation-free, baseline R/RX W0 subset: kernel/kernel, fixed build and expiry train, explicit TIR version, no entitlements, TLS, mutable segments, imports or GPU records. The signer moves PT_NOTE and its file-only SHT_NOTE together without moving the section table; the remaining original bytes participate in the final digest.

        For the AArch64/x64 single-pointer handoff, require a 16-byte-aligned
        ELF entry and the full TVISA §17.2 tagged landing pad in the same RX
        PT_LOAD. The AArch64 W0 veneer tail-branches directly into a file-backed
        body outside the veneer in the same RX segment. The canonical TIR §7.9 string `fn(ptr) -> never abi(c)` gives
        tag `0xd4415060` (no forbidden-value adjustment). The RV64 kernel handoff
        is `fn(i64, ptr) -> never abi(c)`: require tag `0xd8d1d4c7`, LPAD
        `0x1d4c7` and direct JAL x0 into this file-backed RX load. The user
        process has a different one-channel entry on every ISA.

        For QEMU only, the detached archive envelope has exactly the TSG1 shape and signs ASCII `Tarwin boot set v1`, one NUL and 32 raw BLAKE3 bytes of the **entire final archive**, not an image ID or a member digest. A valid signature does not imply valid member hashes, allowed options, security version, or an authorized native kernel. Verify both layers on the same pinned bytes before placement.

        For W1 verifier interoperability, use a fresh disposable identity for the
        system-role images. Never enroll the test corpus in a boot harness:

        ```sh
        sign-fixture init "$work/test-system"
        sign-fixture enroll "$work/test-system" "$work/system-pin"
        sign-fixture sign-user "$work/test-system" aarch64 26.11.1 26.11.2 "init:$ENTRY_TAG_HEX" unsigned-init.elf "$work/init.elf"
        sign-fixture sign-user "$work/test-system" aarch64 26.11.1 26.11.2 framework unsigned-framework.elf "$work/lib.elf"
        Stage0Image w1-bootset "$work/kernel.elf" "$work/init.elf" "$work/lib.elf" "$work/set.tir"
        sign-fixture sign-set "$work/QEMU-ONLY" "$work/set.tir" "$work/set.sig"
        ```

        `verify-user` takes the same role, train and TIR arguments, the signed ELF
        as input and no output path. The init entry tag must come independently from
        the compiled process entry signature; the boot kernel tag is not its ABI.
        Signing checks each image structure, not the pair's SDK identity. See
        `w0/README.md` for the kernel-side contract and remaining launch gates.

        For a real debug process use `sign-w1-users ID ISA INIT LIB NEW-INIT NEW-LIB`
        and `verify-w1-users ID ISA INIT LIB`. These check both image profiles, the
        26.11.1 processCurrent export and eager import, and the exact historical
        SDK metadata. Only the signed user images go in the boot set. Provision
        the SDK and its separate `sign-w1-debug-sdk ID ISA SDK NEW-RECEIPT` result
        in protected installation storage; the boot set cannot select its own SDK.

        The public enrollment format is `TQE1`, u64le earliest allowed UTC Unix second, u64le last allowed second (intersection of both leaves and root), BLAKE3-256 of the exact canonical enrolled chain JSON, raw Ed25519 key (32), raw ML-DSA-65 key (1952). Pin the **entire** enrollment independently in the emulator-only trust boundary. An attacker-selected enrollment, clock or platform state is not a trust source. Regenerate to rotate; removing the trust record revokes the identity. The host checks X.509 signatures, times, code-signing purpose and the root self-signature at enrollment. No PKI parser or private key belongs in a W0 guest.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
