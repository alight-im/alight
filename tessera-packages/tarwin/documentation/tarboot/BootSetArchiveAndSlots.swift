import DocKit

/// Conceptual guide to the boot-set archive tarboot authenticates and the
/// protected slot state that decides which archive it reads.
@DocPage(title: "tarboot boot-set archive and protected slots", path: "tarwin/tarboot/boot-set-archive-and-slots")
enum TarbootBootSetArchiveAndSlotsGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Section 6.2 boots exactly one object per machine start: a complete signed boot set for slot A, slot B or recovery. There is no directory search, no fallback chain inside the file system and no unsigned rescue path. tarboot first decides through durable protected state which object it may read, then reads exactly that object, and only then authenticates and interprets the immutable bytes. Every other ordering would let the bytes choose the trust decision.
        """#)

        DocText("The TIRA archive is evidence, not instructions").docHeading(1).tocID("tira-evidence")

        DocText(#"""
        A boot set is one TIRA container (TIR 29.6) holding the kernel image, its embedded certificate chain, the signed boot configuration and the driver images as named members. The archive is pinned immutable for the whole of checking and use. Its member table is scanned once, in place, and member paths obey the producer-enforced wire rule exactly: UTF-8 scalars, nonempty components, no NUL or backslash, no drive-letter prefix and no `.` or `..` component. Member offsets describe bytes, never trusted images: the platform signature over the whole archive and every uncompressed member's BLAKE3-256 digest must verify before any payload is interpreted. A member that merely exists in a valid container carries no authority.
        """#)

        DocText("The signature travels beside the archive").docHeading(1).tocID("detached-signature")

        DocText(#"""
        The TIRA container deliberately defines no signature member, so the boot set's signature is a detached TSG1 hybrid envelope in a sibling object, `BOOT-A.SIG` beside `BOOT-A.TIR` on the same volume. The signed transcript is the domain-separated concatenation of the literal `Tarwin boot set v1`, one NUL and the BLAKE3-256 digest of the entire archive, the same hybrid envelope format native-image signatures use. Verification streams the archive digest without copying archive bytes, constructs the transcript in caller-owned fixed storage and validates the Ed25519 and ML-DSA-65 certificate chains against the enrolled platform key chain with the revocation list evaluated at the verified boot chain's trusted UTC rather than any clock the archive could influence. The cryptographic fact of which enrolled signer class validly signed these exact bytes is class-independent; boot policy decides separately which classes may boot. Nothing in the archive is interpreted before this boundary returns, because an attacker-controlled archive must never shape the parser that judges it.
        """#)

        DocText("Selection is durable before the object is read").docHeading(1).tocID("durable-selection")

        DocText(#"""
        Protected slot selection is necessarily an earlier and separate step from admission. An unconfirmed slot's boot attempt must already be decremented in durable protected state before the object it names can boot: an admission that selected internally would either read two objects to choose one or consume two attempts for a single boot. tarboot therefore selects first, spending the try of an unconfirmed slot, falling back in the order the slot state dictates and reaching recovery only when normal slots are exhausted or the recovery key combination was positively read from the device's keys, and only then opens the one object the selection names. The recovery key path is no fallback from the active slot: it selects recovery whatever the slot state says, because section 6.2 rule 3 makes the physical combination the authority rather than persisted state. Persistence uncertainty has no readable object at all and fails closed; zero attempts are never assumed and never reset silently.
        """#)

        DocText("Admission composes authentication, configuration and the floor").docHeading(1).tocID("admission-composition")

        DocText(#"""
        `admitSelectedBootSet` is the one composition. Authentication covers the complete immutable archive before any member is interpreted, with member digests exact constant-time BLAKE3-256 comparisons and flag/option policy taken from the authenticated kernel image rather than from the archive bytes. The debug-image relation is checked before anything else can give it boot effect: kernel options whose signature allowance is valid only on a debug image are refused when the same signed configuration does not carry the debug-image flag. The authenticated configuration must then name the exact selected path, because a boot set valid in slot A refuses to boot in slot B and a train publishes one boot set per slot; its security version must equal or exceed the monotonic rollback floor read from the machine's own counter evidence. Unavailability of that floor is itself terminal evidence: zero is never assumed. Every refusal consumes the attempt already recorded for an unconfirmed slot, so the next boot's ordinary selection is what falls back or reaches recovery rather than any in-boot retry loop.
        """#)

        DocText("Members remain untrusted until their own admission").docHeading(1).tocID("member-admission")

        DocText(#"""
        An authenticated member is a bounds-checked view into the pinned archive, not executable or image-format authority. The kernel image still passes the complete structural ELF inspection, train and target note admission, optional `.tirinit` initializer-table validation and profile-specific installation rules described in the native-image admission evidence guide; driver images pass their own target and initializer admission. The archive scan, the detached-signature verification and the per-member image admission are three independent proofs with three independent refusal evidences, and no success at one boundary substitutes for evidence at another.
        """#)

        DocText("Testing expectations").docHeading(1).tocID("testing")

        DocText(#"""
        Archive tests build TIRA bytes and damage their headers, path encodings, scalar boundaries, ordering and member extents; admission tests drive the composition with authentic and mutated configurations across every selection shape. Behavioral coverage includes rollback floors equal to, above and below the signed security version, missing floor evidence, slot-mismatched configurations, debug-option inconsistency, persistence uncertainty and exact attempt consumption. The boot-set store on the EFI system partition is exercised on model media with a power cut at every write and flush, because durable protected state is the property the whole composition depends on.
        """#)
    }
}
