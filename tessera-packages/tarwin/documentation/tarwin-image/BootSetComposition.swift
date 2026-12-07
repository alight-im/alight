import DocKit

/// Conceptual guide to boot-set composition and detached signing: the
/// producer half of the `tarwin-image` pipeline, from linked native images
/// to one canonical TIRA archive and its TSG1 envelope.
@DocPage(title: "Boot-set composition and signing", path: "tarwin/image/composition")
enum BootSetCompositionGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A boot set is the unit a boot chain actually loads: one TIRA archive carrying the kernel, init, the DeviceKit manager, LibTessera, the policy-named drivers in load order, the measured system root and the canonical boot configuration. Composition is the producer boundary that turns separately linked and signed native images into that archive. It is deliberately more than an archiver: an archive may leave the tool only after the written bytes pass the same inventory, member-digest and native-image role proofs an independent verifier would demand, because a producer that ships bytes its own consumer would refuse has produced nothing.
        """#)

        DocText("What composition proves").docHeading(1).tocID("what-composition-proves")

        DocText(#"""
        `composeBootSetArtifact` packs a complete member set only when the fixed inventory and every native-image role verify. The kernel member must be a kernel image, init a system executable, the DeviceKit manager and LibTessera their own roles, and each policy-named driver a driver image; a correctly formed image of the wrong role is not membership evidence for the slot it does not belong to. Production composition additionally requires every native image to carry a valid hybrid signature structure and proof, so a production artifact cannot miss its section 7.1 signature evidence. `--allow-unsigned` is the explicit bring-up exception, never a silent downgrade.
        """#)

        DocText(#"""
        The proof order is fixed. The archive is packed first; then the exact inventory and native-image verification runs over the written bytes, not over the input files or a parallel in-memory model. Composition-time verification deliberately does not enroll a chain, authenticate a detached signature or choose train and machine evidence: those are release decisions made with independent evidence, and artifact bytes cannot grant them to themselves. The separate verifier can apply explicit boot-set machine evidence using tarboot's own target-feature, scalable-vector and exact-kernel-train primitives, but composition does not invent that evidence from the host.
        """#)

        DocText(#"""
        Device-tree overlays are fixed boot-set members, not auxiliary platform configuration. Members under the `dtoverlays/` namespace are part of the canonical archive, counted by inventory, digest-proved after the drivers and ordered by canonical archive path. Verification publishes their exact authenticated extents in application order so a boot chain can merge precisely the bytes it proved instead of rescanning archive paths or treating unauthenticated files as overlay authority.
        """#)

        DocText(#"""
        Configuration coherence is part of the same boundary. Keeping the early console and verbose bootstrap detail are admissible only when the same signed configuration makes the image a debug image, because output options that expose kernel internals must not survive on a release boot. Composition uses the train's release-signer allowance for this unsigned archive; verification with a detached signature uses the enrolled signer class the proof returns, exactly as tarboot does.
        """#)

        DocText("Boot-configuration production").docHeading(1).tocID("boot-configuration-production")

        DocText(#"""
        The `boot.json` member is measured boot authority, not a hand-written convenience file. `produceBootConfiguration` is the producer-side authority for its canonical bytes: the caller supplies the slot, exact flag spellings, requested kernel-option mask, anti-rollback security version and the signer class whose detached archive signature will authenticate the boot set, or explicitly names the unsigned bring-up case. The producer validates the closed flag spelling, duplicates and policy-bit collisions, signer authorization, train-assigned option bits, the signer's option allowance (zero when no signature exists), the debug-image/security relation and the canonical integer and member-size bounds before emitting anything.
        """#)

        DocText(#"""
        Emission is then closed through the consumer. The exact candidate bytes are reparsed with tarboot's production parser under the same signer policy and must mean bit-for-bit the configuration the caller requested; otherwise the API returns a rejection and no bytes. `tarwin-image-bootconfig` is the narrow command-line form of that library boundary and holds no key. This keeps the configurator, archive packer and boot-time consumer on one contract: a spelling no conforming tarboot can admit never becomes a measured artifact merely because it was syntactically convenient to write.
        """#)

        DocText(#"""
        Composition itself still cannot prove protected boot admission. Slot selection and the monotonic security-version floor live in TPM or secure-element state, never in archive bytes. Verification therefore treats that as a separate optional evidence closure: the caller supplies tarboot's protected selection and current floor, verification composes tarboot's exact `admitBootConfiguration` outcome, and rollback, slot mismatch or uncertain persistence refuse the archive before member evidence is reported as boot evidence. This separation keeps composition reproducible while preventing an otherwise valid archive from silently claiming a slot or anti-rollback state it cannot know.
        """#)

        DocText("Streaming composition").docHeading(1).tocID("streaming-composition")

        DocText(#"""
        A production boot set is large, and its size must never be the composing machine's resident memory requirement. `composeBootSetArtifactFiles` in `TarwinImageHost` is the file-backed form of the same composition: member payloads pass through bounded chunks into a temporary archive beside the destination, the written bytes are re-proved through the same verification boundary, and only then does the archive atomically replace its destination. A refused composition removes the temporary file; no partial or unverified artifact ever occupies the destination path.
        """#)

        DocText(#"""
        Atomic installation is evidence, not convenience. Replacement succeeds only after every proof has passed, and syncing the containing directory must prove the new name durable. When durability cannot be proven the composition reports exactly that uncertainty rather than letting the caller assume either the old or the new archive survived. Durability is a fact about the filesystem the tool cannot repair after the fact, so it is reported as its own outcome.
        """#)

        DocText(#"""
        File-backed members cross the host boundary in bounded bulk reads rather than one host read per byte, and a member that changes size or becomes unreadable mid-stream refuses the composition. Where a byte source exposes bulk extents, member digests and the whole-archive identity stream those extents through tarboot's incremental BLAKE3 proof, with the consumer's byte-at-a-time pass remaining the fallback a failed bulk read degrades to rather than substitute evidence. A failing or truncated read refuses the artifact instead of producing evidence over substitute bytes.
        """#)

        DocText("Canonical bytes").docHeading(1).tocID("canonical-bytes")

        DocText(#"""
        Composition is reproducible: members are sorted into input-order-independent canonical bytes, so equal contents produce an identical archive regardless of how the composing invocation happened to enumerate them. The file-backed producer emits the byte-identical canonical archive the in-memory composition returns for equal members, which is what makes the two forms interchangeable evidence rather than two artifacts that merely resemble each other.
        """#)

        DocText(#"""
        The whole-archive BLAKE3-256 is the artifact identity. It is reported at composition time, carried in verification reports and bound into the detached TSG1 transcript, so the archive a release pipeline composed, the archive a verifier inspected and the archive a signer authenticated are provably one object. Reproducibility is what gives that identity meaning across independently built copies.
        """#)

        DocText("Detached signing").docHeading(1).tocID("detached-signing")

        DocText(#"""
        Boot-set signing follows the same keyless two-step shape as image signing (IM-010): no private key ever enters the signing process. `tarwin-image-bootsign message` streams the BLAKE3-256 of the complete immutable archive, constructs the exact domain-separated transcript both algorithms sign and writes those bytes; the key holder signs them elsewhere; `tarwin-image-bootsign attach` verifies both the Ed25519 and the ML-DSA-65 values as the consumer's hybrid proof over the exact wire envelope against the chain leaf keys, then writes the canonical TSG1 envelope the archive travels beside. A signature no consumer could ever authenticate is refused at attach time rather than shipped.
        """#)

        DocText(#"""
        The transcript binds the whole-archive digest and nothing else, which is exactly what makes it reproducible evidence: the same archive signs to the same transcript on any machine, and a mutated archive is a different transcript rather than a signature failure with ambiguous cause. Chain enrollment, revocation admission and signer-class policy remain the installation's separate release decisions; the envelope is cryptographic evidence, not enrollment authority.
        """#)

        DocText(#"""
        The detached signature covers archive bytes, not member authentication. A valid archive signature proves the archive is what its signer released, but tarboot and the verifier still authenticate the kernel member's embedded section 7.1 proof and the embedded proofs of init, the DeviceKit manager, LibTessera and every policy-named driver, so a signed production boot set cannot carry an unsigned, revoked, unenrolled or malformed non-kernel image merely because the whole-archive signature covers its bytes. Only the kernel is required to share the archive signer class.
        """#)

        DocText("Composition in the pipeline").docHeading(1).tocID("composition-in-the-pipeline")

        DocText(#"""
        The release pipeline orders the boundaries so each consumes only proven evidence: `tarwin-image-link` produces unsigned native images of each role, `tarwin-image-sign` prepares and attaches their embedded proofs, `tarwin-image-bootconfig` produces the canonical configuration under the intended signer policy, `tarwin-image-compose` forms the archive, `tarwin-image-bootsign` prepares and attaches the detached envelope, and `tarwin-image-verify` independently proves the finished artifact against caller-supplied roots, revocations and trusted time. Repeated composition and envelope attachment of the same inputs are byte-identical, and every refusal exits nonzero with its cause on standard error so automation never scrapes prose.
        """#)

        DocText(#"""
        What composition deliberately does not do matters as much as what it does. It does not link images, sign embedded proofs, enroll chains, choose signer policy or authenticate trains. Each of those is a separate boundary with its own evidence, and composing them into one tool would let one compromised or mistaken step launder the evidence of another. The pipeline is a sequence of narrow proofs precisely so that a release decision can name which boundary failed.
        """#)
    }
}
