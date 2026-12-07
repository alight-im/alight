import DocKit

/// Index of the Tarwin image-format, boot-option and artifact-validation
/// documentation shard.
///
/// This is conceptual documentation for the implementation in
/// `tessera-packages/tarwin/tarwin-image`. It explains how the pieces compose
/// and which evidence each one establishes; the exact compatibility ledger
/// remains `docs/coverage.md` and the design-choice ledger remains
/// `docs/decisions.md` until those conversions are complete.
@DocPage(title: "Tarwin image and boot artifacts", path: "tarwin/image")
enum TarwinImageDocumentation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        The `tarwin-image` package owns the producer and independent validation boundary for Tarwin native boot images. It converts a static position-independent ELF link into the Tessera image profile, carries and signs the image's metadata, composes boot-set archives, stages kernel images for emulator bring-up and verifies artifacts against the same consumer inspections used by tarboot and the kernel loader.
        """#)

        DocText(#"""
        The important boundary is evidence, not convenience. Producer-side construction proves that malformed or unverifiable bytes never leave the tool; independent verification proves that an artifact a release pipeline did not just build still has the structure, build identity, signature proof, chain evidence and boot-set membership it claims. Neither side installs trust policy by itself: enrolled roots, revocations, trusted time, signer-class policy, train admission, CPU admission and installation context remain decisions of the consumer that supplies them.
        """#)

        DocText("Pages").docHeading(1).tocID("pages")

        DocText(#"""
        Native image format (`tarwin/image/format`) — the ELF and Tessera-note shape of a native image, the role-specific kernel exception, loader records, metadata sections, build identity and hybrid signature transcript.
        """#)

        DocText(#"""
        Kernel image memory model (`tarwin/image/kernel-memory-model`) — the 2^18-position virtual lattice, the four-class protection map, the separately randomized startup ranges and the kernel's first translation tables, all re-proven at entry rather than trusted from the handoff.
        """#)

        DocText(#"""
        Boot options and the kernel handoff (`tarwin/image/boot-options`) — the train 26.11.1 command-option assignment, debug-only effects, exact kernel placement geometry, memory-map ownership and the kernel-side depth validation of the Appendix A.1 handoff.
        """#)

        DocText(#"""
        Boot-set composition and signing (`tarwin/image/composition`) — the producer boundary from linked native images and a producer-proven canonical boot configuration to one canonical TIRA archive: streaming file-backed composition, atomic installation, reproducible canonical bytes, the whole-archive artifact identity and the keyless two-step detached TSG1 envelope.
        """#)

        DocText(#"""
        Device-tree overlay staging (`tarwin/image/device-tree-overlay-staging`) — how authenticated `dtoverlays/` members are exposed as verified archive extents, merged through tarboot's own primitives and reserved as canonical handoff backing in a sparse emulator image.
        """#)

        DocText(#"""
        Native image conversion (`tarwin/image/conversion`) — the producer contract of `tarwin-image-link`: relocation consumption into the RELR table, exact loader-evidence carriage, exports, the kernel-role exceptions, layout, canonical notes and the proofs against both consumers.
        """#)

        DocText(#"""
        Artifact verification pipeline (`tarwin/image/verification`) — how link, sign, compose, boot-set signing, verification and staging compose, what each command proves, and the limits of unsigned bring-up evidence.
        """#)

        DocText(#"""
        Machine and execution admission (`tarwin/image/machine-admission`) — the validation boundaries after authentication: execution admission, the judge-once shared-execution shape, boot-set machine evidence and why every machine fact is independent input rather than artifact or host inference.
        """#)

        DocText(#"""
        Measured-boot staging evidence (`tarwin/image/staged-measurement`) — how `tarwin-image-stage` reproduces the measurement, event-log, memory-ownership, entry-state and placement facts a production boot chain establishes, and exactly which claims remain host-side evidence.
        """#)

        DocText("Reading the implementation").docHeading(1).tocID("reading-the-implementation")

        DocText(#"""
        `TarwinImage` is kernel-linkable and non-allocating. It owns the architecture position set, image protection model, startup randomization primitives and first translation-table builder. `TarwinImageLink` is hosted producer and verifier logic. `TarwinImageHost`, `TarwinImageStage` and `TarwinImageVerify` are hosted boundaries over files, staging artifacts and the verification command. The nested `bootopts` package is kernel-side boot-handoff policy and validation built over `TarwinImage` and `TarwinBoot`.
        """#)

        DocText(#"""
        The package deliberately composes consumer implementations rather than paraphrasing them. Tarboot supplies boot-set archive, placement, installation and handoff proofs. TarwinLoader supplies ELF, note, signing, certificate, revocation and native-image authentication proofs. Where a mirror is unavoidable because the package graph would cycle, tests compare behavior across the two sides rather than copying constants as a substitute for behavior.
        """#)
    }
}
