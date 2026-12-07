import DocKit

/// Conceptual guide to verified probe admission and train trust.
@DocPage(title: "Tarwin probe verification and trust", path: "tarwin/probes/verification-trust")
enum ProbeVerificationAndTrust {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Verification at attach time is a composition of cryptographic authentication, device provenance, train revocation and canonical parsing. None of these facts is self-authenticating inside the probe. The trusted public-key halves come from the device-key custody chain, locality comes from secure-element or TPM evidence established outside the artifact, and revocation comes from the current validated train revocation member.
        """#)

        DocText("Authentication before structure").docHeading(1).tocID("authentication-before-structure")

        DocText(#"""
        `Probe.attach` copies the wire image and detached signature once into pinned kernel memory. The image half is authenticated before ELF or manifest structure is trusted, and parsing then reads that same immutable copy. `admitVerifiedProbeAttachWire` is the whole-wire form and `admitVerifiedProbeImage` the detached adjacent-range form used by the system-call machine; both are the same authenticate-then-inspect operation rather than two verification implementations. This ordering closes the time-of-check/time-of-use gap: user memory cannot change the bytes after verification, and unauthenticated bytes never become a parser's authority.
        """#)

        DocText(#"""
        `ProbeSignatureVerifier` owns one fixed verification workspace per kernel composition. `ProbeVerificationStorageLayout` computes that workspace as one page-rounded boot extent: canonical-signing-input scratch followed by the exposed ML-DSA work lanes, with the verifier object proved disjoint from both before initialization. The verifier computes the BLAKE3-256 build identifier before either cryptographic primitive, takes one atomic signer/image revocation snapshot as a cheap precheck, proves the image, signature, public keys, canonicalization scratch and ML-DSA work area disjoint, and only then invokes Ed25519 and ML-DSA-65 verification. After those long primitives it takes a fresh atomic admission snapshot, rechecks both revocations and compares the authenticated manifest train with that snapshot's train before `.authentic` can escape. A workspace already in use answers busy rather than sleeping in the attach path.
        """#)

        DocText("Train trust").docHeading(1).tocID("train-trust")

        DocText(#"""
        Live trust is a two-slot canonical-wire revocation directory. An authenticated train update is copied into the inactive slot, validated in that exact copy, required to be a permitted monotone update of the published member and atomically published. Lookups binary-search canonical bytes and do not parse revocations into a heap representation or scan probe history. The verifier does not combine independent train, signer-revocation and image-revocation reads: `probeAdmissionFacts` holds one validated wire slot while it projects all three facts, so an update cannot pair the newer train with the older smaller revocation list. Verification takes that snapshot once as a cheap precheck and again after hybrid cryptography; a same-train monotone update or train publication landing during the primitives is therefore rechecked before `.authentic` is possible. Before the first train installs, lookup is fail-closed and admission reports the missing train evidence rather than misnaming that absence as a signer revocation.
        """#)

        DocText(#"""
        `ProbeTrainRevocationStorageLayout` makes the live-trust backing exact at boot: two equal canonical-wire copies, two validated-list slots, the immutable 32-byte Ed25519 public half, the immutable 1,952-byte ML-DSA-65 public half and the exact one-through-twenty-byte device-signer serial live in one checked page-rounded extent. Its install operation initializes only a directory object proved aligned and disjoint from every backing byte, and the directory itself refuses typed list storage overlapping either wire copy. The key halves are still copied through `copyProbeDeviceVerificationKeys`; private halves never leave the keyring.

        Boot can make that identity atomic with the rest of verified-probe composition through `VerifiedProbeBootInitialTrust`. The initial trust input names the pinned kernel keyring, two references that must form the canonical probe-role device signing pair, the exact signer serial, already authenticated initial revocation member, expected running train and key-extraction scratch. `VerifiedProbeBootStorageLayout.install` then copies keys and serial and publishes the train inside the not-yet-visible directory. `installInitial` validates the copied canonical member and compares its train after copying, so a mutable input cannot pass as one train and publish another. A wrong key, serial or train erases the identity bytes and fails before any probe object location is initialized; without initial trust the directory simply remains empty and fail-closed.
        """#)

        DocText(#"""
        `ProbeTrainVerificationTrust` joins that directory to the pinned public-key halves, exact certificate serial and externally established device locality. The train admitted for probe verification follows the installed revocation train. Once both signature halves verify, the verifier extracts the target and train from the complete canonical manifest in those authenticated bytes and requires exact equality with the train in the post-cryptography admission snapshot. A validly signed old-train image is therefore a train mismatch, not an admitted probe and not an image-revocation false positive; publishing the newer train immediately makes that answer fail closed.
        """#)

        DocText("Backing protection").docHeading(1).tocID("backing-protection")

        DocText(#"""
        Authentication does not itself make memory safe to execute. `ProbeVerifiedBackingStore` reserves fixed range and pin slots before invoking platform primitives, refuses overlapping executable ranges, synchronizes instruction fetch before writable-to-executable transition, installs the helper vector byte-for-byte — helper entries, the boot-installed stack-protector guard and the kernel failure entry — and seals it read-only before sealing text, and requires exact live spans or nonzero pin tokens for unseal and unpin. Pin ownership is direct rather than scanned: free slots form one intrusive chain, and a token carries its mixed-radix slot index plus generation so release names exactly one live reservation in constant time even when every other slot is occupied. Arithmetic exhaustion retires the slot rather than letting a stale token alias a later pin. Executable ranges occupy one intrusive AVL tree keyed by base address, so overlap admission and exact release cost a logarithmic number of fixed-slot comparisons rather than a scan of the resident probe population; transitional sealing and unsealing ranges remain ownership witnesses until their platform primitive finishes. Failure leaves text unsealed or rolls the vector seal back atomically from the caller's view.

        `ProbeVerifiedBackingStorageLayout` is the boot half of that ownership rule. For `probeSlots` simultaneous Probe objects it computes exactly `2 * probeSlots` protection-range slots and `64 * probeSlots` map-pin slots in one page-rounded pinned extent, exposes the typed tables, and installs the noncopyable backing store only when the extent is aligned and large enough and the store object itself is aligned and disjoint from every backing byte. The arithmetic is package evidence; the kernel boot allocator still chooses and owns the memory.
        """#)

        DocText(#"""
        The helper vector is part of the sandbox, not an optimization. Signed probe text reaches kernel helpers only through the read-only vector page directly below the text; the same page supplies the guard value and nonreturning failure entry used by compiler-generated frame checks. Comparing the installed vector before sealing catches corruption or partial installation before the sandbox boundary is armed.
        """#)

        DocText("Remaining integration evidence").docHeading(1).tocID("remaining-integration-evidence")

        DocText(#"""
        These mechanisms are production-shaped kernel surfaces, and the native hit probe now supplies booted-machine evidence for their executable-byte boundary: on real aarch64, x64 and rv64 QEMU boot images the fixture kernel copies complete compiler-signed `Probe.attach` wires once, authenticates and parses those bytes with the production verifier, installs the helper vector over the metadata page directly below text, enters the canonical entry through pinned `ProbeLoadedImage` records and one production `ProbeDispatcher`, passes typed `ProbeContext`/`ProbePacket` evidence into hits, reports the dispatcher's current helper frame, and drives trap recognition plus architecture frame repair through the same dispatcher, `ProbeTrapFrameRepair` and shared three-way recovery classification. `VerifiedProbeBootStorageLayout` closes the full memory-composition contract by deriving probe image slots from the verifier maximum plus signature, placing probe-space, verifier, backing-store, dispatcher, instruction-meter and live-trust backing in one checked extent, and atomically installing all seven object locations only when they are mutually disjoint and the policy CPU population exactly matches execution and metering. It also installs the canonical kernel-wide hook order and exposes the exact meter-evidence object whose per-CPU arming gates attach. `VerifiedProbeBootComposition` and `VerifiedProbeArchitecturePort` close the package-side composition contract further: hook execution, provider construction and trap recovery necessarily share one dispatcher, architecture frames implement only the small `ProbeTrapFrameRepair` operation and receive the three-way foreign/recovered/refused classification, `meteredHit` binds execution to a `ProbeInstructionMeterSource` whose architecture counter reader cannot be replaced by a zero closure without failing closed, and `meteredObserve`, `meteredFilterPacket` and `meteredFilterEndpoint` give observation and network sites the exact fail-closed verdict conversion rather than a second local interpretation. Complete production evidence still requires the reference kernel to use that composition, connect its architecture counter reservation and reader to `armInstructionMeters` and `ProbeInstructionMeterSource`, register kernel-specific hook sites after the canonical six, implement the architecture frame conformance and current-CPU helper-frame thunk, and attach armed filters through the trace and network services.
        """#)
    }
}
