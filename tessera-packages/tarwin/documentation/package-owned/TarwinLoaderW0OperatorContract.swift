import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/tarwin-loader/w0/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "Stage-0 QEMU verification", path: "tarwin/loader/w0/operator-contract")
enum TarwinLoaderW0OperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Experimental, verification-only Swift for disposable emulator kernels. This
        is not an audited production crypto library. No keys are generated and no
        private key material is compiled into this module.

        Edwards arithmetic follows [public-domain TweetNaCl](https://tweetnacl.cr.yp.to/)
        and RFC 8032. The verifier rejects noncanonical points/scalars, negative zero,
        the identity key and keys outside the prime-order subgroup. SHA-512 uses
        FIPS 180-4. The public-data scalar multiplication is variable-time.

        ML-DSA-65 follows FIPS 204 with SHAKE from FIPS 202. The eight polynomials
        (8 KiB) live in caller-provided scratch. The small test fixture is public
        verification data only (key, context, message, signature) from
        [NIST ACVP-Server, ML-DSA sigVer FIPS204, group 3 case 43](https://github.com/usnistgov/ACVP-Server/tree/master/gen-val/json-files/ML-DSA-sigVer-FIPS204).

        Run `swift test -c release` here. Passing these host vectors does not
        authenticate an archive or constitute a guest boot.

        The EFI harness imports `TarwinW0Verify` after `KCore`, `TarwinBoot`,
        `Tarboot` and `TarwinLoader`. Pass independently established trusted UTC,
        security floor, slot, debug-emulator authorization, train/TIR, address limit
        and real CPU baseline support in `W0Policy`. Missing inputs must not be
        substituted from the signed file. Compile/link this package only in a
        disposable debug harness. Supply an independently provisioned TQE1 pin, the
        detached TSG1, the exact TIRA snapshot and private disjoint scratch (54 BlakeCv,
        2048 Int32, 1024 message bytes) to `authorizeQEMUStage0`. Keep the returned
        ELF slice pinned, DMA-inaccessible and immutable through placement; never
        reopen the ESP. The call neither maps pages nor transfers control.

        The W0 archive must have exactly two disjoint uncompressed members,
        `boot.json` and `kernel`. Their individual BLAKE3 digests, the canonical
        debug configuration, rollback floor, both layers' hybrid signatures and
        the kernel's identity, role, train, CPU and relocation-free R/RX subset
        all have to pass. Release mode and non-enrolled machines must not call this
        entry point. This is not a production trust-store or PKI implementation.

        The default host suite checks actual tagged AArch64 and x64 archives from
        the platform's Embedded Swift kernel, without executing them. The previous
        signed but untagged AArch64 entry must fail. The public corpus is confined to
        the test target; the captured UTC is an independent test input from that
        run, never a clock to use in the guest. No private key is in the corpus.
        """#)

        DocText("W1 restricted user-set verification").docHeading(1).tocID("w1-restricted-user-set-verification")

        DocMarkdown(#"""
        `authorizeQEMUStage1(archive:signature:enrollment:systemEnrollment:policy:contract:hashes:polynomials:message:)`
        is the debug-QEMU verification entry point for AArch64, x64 and RV64. Use the W0 modules, scratch sizes,
        real CPU checks, UTC, slot and TPM floor above. The boot pin covers the
        archive and kernel; the system pin covers each user image. The two TQE1
        public pins and `EarlyRIDLContract` (ABI UUID,
        exact RIDL symbol, canonical interface SHA-256 and function type tag) must
        be installed independently. Do not copy any from the archive or assume a
        platform-dependent symbol RVA or a fixed load address. The verifier requires
        the process-entry tag from Tarwin §11.2 (`0x4d3e7643`) and the corresponding
        BTI, ENDBR64 or labelled LPAD; callers
        cannot substitute the W0 handoff tag or an interoperability fixture's tag.
        The installed contract must also match the published 26.11.1
        `LibTessera.processCurrent` freeze. Matching the unsigned freeze proves
        compatibility only: it does not supply a signing identity or enrollment.
        Use `withProvisionedDebugW1SDK` to authenticate the SDK bytes and the
        machine-specific receipt under the protected system pin and trusted clock.

        The accepted TIRA has four disjoint, uncompressed, hash-verified members:
        `boot.json`, `kernel`, `tessera.init` and `LibTessera`. Each native image has
        its own verified TSG1. The userspace subset has one file-backed RX load per
        image, no grants, TLS, runtime lookups, dispatch slots or initializer tables;
        init has one eager function import inside RELRO, and the framework has no
        entry or imports. A `.tirinit` table is outside the restricted intake rather
        than work the handoff may skip.
        The result borrows the same immutable member bytes, gives the exact RX
        intervals **as RVAs**, and resolves an import slot to a tagged export RVA.
        `archiveSHA256` covers the complete TIRA (excluding its detached signature);
        `configurationSHA256` covers exactly the authorized `boot.json` member, not
        reserialized JSON. `verifyFirmwareMeasurements` walks the protected log once,
        requires the ordered PCR 8 archive and PCR 9 configuration extend events to
        carry exactly those digests, applies the developer-mode statement rule and
        compares complete PCR 8/9 replays with live reads before returning the
        pre-init PCR 10 replay. `initSHA256` covers the entire signed init ELF, not
        its archive directory entry, BLAKE3 build ID or rounded code range.

        The separate debug `authorizeQEMUSystemRoot` profile requires those four
        members **and exactly one** uncompressed `system.trfs.root`. Ordinary W0/W1
        never accept it. The result's `bootSet` borrows the same immutable signed
        archive; `metadataHeadSHA256` copies the 32 nonzero-as-a-whole raw digest
        bytes from its BLAKE3-checked, disjoint fifth member. It is not a sector
        number, a hash of the digest, or authority to mount. The consumer must
        verify the actual nonempty TRFS head and compare SHA-256 of its 4096 bytes
        before measuring it or publishing a read-only system mount.

        `SystemRootCorpus` uses independent host-test keys and a W0 test kernel;
        do not boot it. Each malformed archive reconstructed by `RootFixture` has
        its own valid detached signature. The positive root is SHA-256 of I/O's
        TRFS fixture metadata head, not of an empty reference.

        `set.addressPlan(for:occupied:nextRandom:)` chooses both image reservations from
        Appendix A.2's image window. Hold exclusive map ownership, pass every
        occupied image reservation in ascending order, and draw from the seeded
        kernel CSPRNG. Commit the returned pair atomically before releasing the
        lock. The planner counts aligned starts after fragmentation and rejects
        entropy below 28 bits, including for the second image after placing init.
        It may refuse a tight pair before drawing if it cannot guarantee enough
        framework positions for every init bias. A result gives the exact library
        RX bounds, slot VA, target VA, per-ISA slot format, and pages
        to seal. None is evidence that a mapping exists or a pointer is signed.

        Before entry, the kernel must still establish private mapping provenance and
        page-table protection, authenticate executable pages as required by the
        machine, enable CFI, seal RELRO, extend PCR 10 with `initSHA256` and publish
        the protected event log. Verification does none of those things itself.
        `set.measureInitForEntry(evidence:port:state:log:)` is the exact W1 PCR 10
        composition: it binds evidence returned by `verifyFirmwareMeasurements` to
        the published log prefix, derives the transaction from the authenticated
        `initSHA256`, measures the pinned init member through TarwinBoot's TPM event
        sequence, and appends one `tessera.init` event. A mismatch is refused before
        any TPM command or log mutation; a transaction failure stops the measurement
        log and is never retried for entry. Success returns an opaque
        `W1InitMeasurementProof` bound to the exact archive; copying the digest does
        not make one.
        `set.installUserImages(plan:processMemory:libraryMemory:signer:)` stages the
        two verified ELF members into exact, disjoint private reservations indexed by
        image RVA. It validates the plan, reservation sizes, overlap, RELRO slot and
        tagged target before the first write; a refusal leaves both reservations
        unchanged. It writes the eager import exactly once: raw on x64 and RV64, or
        signed through the caller's process-IA `StoragePointerSigner` with the plan's
        storage modifier on AArch64. The import is still private and RELRO remains
        unsealed. On x64 and RV64, `prepareCFIImportPage` remains the narrower helper
        for reconstructing one slot page when the platform composes pages itself. The
        checked thunk uses the full tag plus IBT or labelled LPAD; neither helper
        enables either. Seal RELRO read-only/non-executable with no writable aliases
        before entry.

        `captureUserExecutableSegments(processNodes:libraryNodes:)` captures the two
        verified RX segments for demand page-in. The caller supplies pinned, disjoint
        BLAKE3 witness-cache storage for each immutable ELF; construction recomputes
        each complete authenticated tree before a descriptor exists. A fault uses the
        descriptor's image RVA to select its file page and proof, verifies the exact
        private frame against the signed build identifier and only then zeroes bytes
        outside the segment. The capture neither installs a PTE nor grants entry.

        `segments.serveUserCodeFault(address:plan:processNodes:libraryNodes:witnesses:frame:)`
        answers one raw faulting user virtual address of the placed pair. The plan's
        reservations, never caller input, translate the address to an image-relative
        page; the same pinned witness caches must be supplied unchanged. A fault in
        neither reservation, a frame that is not exactly one machine page, witness
        scratch aliasing the frame, or a page outside the file-backed RX segment is
        refused with the frame byte-for-byte untouched, so a half-verified page can
        never be published. A frame that does not verify against the authenticated
        build identifier is `.verificationFailed`: discard it and terminate the
        process with CodeSignatureInvalid, never retrying through an unsigned
        mapping. On success the frame alone carries the verified page, file bytes up
        to the end of the segment and zeros beyond it, and the outcome names the
        exact page-aligned fault address and image; publishing it, installing the
        PTE and the entry handoff remain the caller's.

        `set.admitInitialUserEntry(plan:measurement:processProtections:bootstrapChannel:)`
        is the loader gate after staging, measurement, page protection and RELRO
        sealing. It requires the measurement proof returned for the same archive,
        revalidates the fixed-tag startup landing pad in the immutable signed init
        ELF, requires both restricted images to be initializer-free, checks exact
        one-byte-per-page protection evidence independent of the images, requires
        the entry page present/read/executable and nonwritable, requires every
        writable-import page sealed present/read-only/nonexecutable, and derives the
        exact LibTessera system-call interval at its placed base. Admission returns
        only the initial PC, bootstrap-channel argument, fixed type tag and
        system-call interval for the thread machine. It neither installs a PTE nor
        enters user mode.

        `InteropW1` is **host test data, not a boot set for execution**. Its two
        fresh public pins, UUID, ABI hash, entry tag, export and stub bodies are
        test-only. The writer supplied both ELF files, and the platform's
        `stage1BootSet` assembler packed the signed members. The two other sidecars
        cover correctly rehashed, repacked archives with one invalid native
        signature (init Ed25519 or library ML-DSA-65), so a valid detached
        signature alone cannot pass. No production or live-harness key was used.

        To also exercise a newly signed fixture on the host, set
        `W0_TEST_ARCHIVE`, `W0_TEST_SIGNATURE`, `W0_TEST_ENROLLMENT` and
        `W0_TEST_UTC` (an independently supplied Unix time) for the test command.
        Set `W0_TEST_MACHINE` and `W0_TEST_ENTRY_HEX` from the expected build
        manifest for other targets (defaults: `aarch64` and `4010`).
        """#)

        // tarwin-operator-conversion-source-end
    }
}
