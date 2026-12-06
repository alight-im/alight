import DocKit

/// Operational semantics, durability, performance evidence and library
/// surface of Tarwin release packaging.
///
/// Converted from the final sections of
/// `tessera-packages/tarwin/packaging/README.md`. The markdown original
/// remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "Tarwin packaging operations", path: "tarwin/packaging/operations")
enum PackagingOperationsGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Packaging operations are release gates, not convenience copy commands. Each one separates three questions that are easy to collapse: whether bytes are intact, whether they reproduce the canonical artifact spelling and whether the signed train and recovery boot set authenticate under installation trust. Keeping those questions distinct is what lets a mirror, ZIP archive or disk image be moved through an untrusted channel without the channel becoming part of the device's trust decision.
        """#)

        DocText("Output durability").docHeading(1).tocID("output-durability")

        DocText(#"""
        Every operator-visible output of the packaging package, whether a single artifact or a staged directory tree, is written below a private temporary sibling and moved into place only after its complete bytes are synchronized. Directory trees are walked once at that boundary, children before parents, so the objects inside the tree and the directory entries that name them reach the host platform's durability barrier before the root rename. After the rename the output directory chain is synchronized upward; macOS uses its full power-cut barrier where the volume provides one.
        """#)

        DocText(#"""
        A failure of any barrier fails the operation: release automation never receives success for output whose namespace or bytes were not ordered. The tree pass is bounded by the publication format's object count and the directory pass by path depth, so durability adds release-time work proportional to the objects being published rather than to mirror or release history.
        """#)

        DocText(#"""
        Existing outputs are never replaced. An output conflict is part of the contract rather than a convenience overwrite, because release automation must not lose the only copy of a previously authenticated artifact or mistake a stale artifact for the one just produced. Private staging directories are removed on failure; an operator-visible output appears only after authentication and production complete.
        """#)

        DocText("Evidence interpretation").docHeading(1).tocID("evidence-interpretation")

        DocText(#"""
        `verify` is archive integrity evidence: it proves the archive's stored object extents and trailer agree with its index. `validate` is end-to-end artifact evidence: it extracts only after that integrity proof, validates the extracted publication under installation trust and cross-checks the archive header against the signed manifests. `metacheck` and `catalogcheck` are reproduction evidence for small discovery records. `releasecheck`, transport checks and bundle checks are layout, transport and family evidence respectively. `mirrorcheck`, `mirrordiscoverycheck` and `mirrorsitecheck` are post-upload evidence that the bytes a device would actually fetch are the authenticated bytes.
        """#)

        DocText(#"""
        None of these gates is target boot acceptance. They do not prove the train boots on QEMU or hardware, that section 34 suites pass or that performance gates are met. Conversely, a boot-tested train is not releasable until these packaging gates pass: release automation needs both evidence classes and must not read one as the other.
        """#)

        DocText("Machine-readable validation evidence").docHeading(1).tocID("validation-evidence")

        DocText(#"""
        Offline artifact-validation commands and the three post-upload served-mirror gates can retain a successful result as one canonical TVV record with `--evidence`. Single-train validation uses TVV format version 1, a fixed-width digest-trailered audit record: it names the operation, train, kernel architecture, security facts, validation instant, anti-rollback floor and root/driver/revocation populations; carries the target root, kernel digest, validation subject size and digest; and binds one digest of the complete semantic validation report plus one digest of the exact ordered installation-policy inputs. It is audit and reproduction evidence, not installation trust and not a signature. Complete mirror-release and served mirror-site validation authenticate a population, so `mirrorreleasecheck` and `mirrorsitecheck` use TVV format version 2 and additionally bind the catalog-ordered train-population count and digest plus the aggregate effective-revocation byte count.
        """#)

        DocText(#"""
        For a train package, macOS transport or recovery image the subject is the artifact's whole byte object. Train-package evidence uses the size and digest the archive validation pass itself proved rather than reopening the mutable input afterward. ZIP64 validation likewise hashes the exact local-record, object, central-directory and end-record sequence it checks and extracts, while UDIF validation hashes the ordered media, XML and trailer bytes whose checksums and structure it checks. Recovery volume and disk-image validation reproduce the deterministic artifact authenticated inputs imply and hash the presented image during that exact comparison pass. Carried and bootable recovery-media validation similarly hash a canonical framed path, size and byte transcript during the same streaming comparison that proves every media byte equal to its authenticated input; ignored macOS metadata never enters that transcript. Evidence therefore comes from validation reports that carry the artifact or transcript digest, never from a second open of a mutable path. For a release layout the subject is the canonical TRL1 inventory and for a bundle the canonical TRB1 inventory. An exact local mirror payload has no inventory object, so its subject is the canonical extracted-tree digest whose framed path, size and byte transcript extraction established while writing the authenticated objects and validation carried across byte-for-byte comparison; its byte count is the aggregate compared object bytes. A complete mirror release uses the same no-reread principle at the document-root boundary: its subject transcript frames every catalog, metadata and publication-object path, size and digest in canonical order, with object digests carried from the authenticated extraction that exact validation compared byte for byte. Served-mirror evidence uses the digests the post-upload comparisons carried: payload evidence binds the exact object-tree transcript, discovery evidence binds the complete served catalog/metadata document pair, and site evidence binds the complete served document tree. The record stays small while remaining tied to the object digests validation established. Evidence output is atomic and never overwrites an existing audit record.
        """#)

        DocCode(#"""
        tarwin-package-pack releasecheck --release <release-directory> --evidence <validation.tvv> \
          (--release-root <der> | --platform-root <der>)... --boot-driver <member>... \
          [--trust certified|standard] [--revocations <member>] \
          [--now <unix seconds>] [--security-floor <version>]
        tarwin-package-pack evidencecheck --evidence <validation.tvv> --release <release-directory> \
          (--release-root <der> | --platform-root <der>)... --boot-driver <member>... \
          [--trust certified|standard] [--revocations <member>] \
          [--now <unix seconds>] [--security-floor <version>]
        """#, language: "sh")

        DocText(#"""
        `evidencecheck` is deliberately not a digest-only shortcut. It decodes the retained record, chooses the artifact or served-mirror input required by the operation stored inside it, runs the complete validation again under the explicitly supplied policy, reconstructs the evidence and requires exact structural equality. Served discovery evidence uses `--discovery-prefix` so that input cannot be confused with the repeated `--release-prefix`/`--package` source pairs of complete-site evidence. The validation instant and security floor recorded in the evidence are reused unless explicitly overridden; roots, trust class, revocation bytes and boot drivers remain explicit operator inputs. A stale artifact or changed served byte, wrong operation, deliberately wrong validation instant or floor, changed root order, changed driver order or changed revocation member fails closed.
        """#)

        DocText("Parallelism and scale").docHeading(1).tocID("parallelism-scale")

        DocText(#"""
        Large-object operations stream. Publication validation reads each image object in one pass and rereads only small metadata sectors; archive packing hashes once and copies each distinct object identity once; archive verification reads the archive sequentially; mirror comparison streams the mirror response and authenticated object together. The implementation does not hold a system image in memory.
        """#)

        DocText(#"""
        Independent release-layout production and checking lanes run in parallel where the contract permits it. Package and metadata emission run beside recovery-image generation, reproduction checking uses the same two lanes, and the six whole-object inventory hashes use the host's processors. Multi-release mirror extraction, authentication and metadata derivation likewise run in parallel bounded to the host's processor count. Results collect in the serial contract's canonical order, so artifact bytes, reports and first failure identity do not depend on scheduling.
        """#)

        DocText(#"""
        Operation-level benchmarks are part of the package's evidence. `LargePublicationBenchmarkTests` covers publication validation throughput, `TrainPackageArchiveTests` large packing throughput, `TrainReleaseMetadataTests` maximum-edition metadata emission, decoding and update planning, `MirrorValidationTests` staging and layout validation duration, `MirrorReleaseTests` complete mirror trees and parallel multi-train work, `MirrorSiteTests` complete served-site validation, `TrainReleaseCatalogTests` the maximum catalog population, `TrainValidationEvidenceTests` maximum-population mirror-release evidence construction, and `RecoveryMediaTests` recovery media, disk image, release layout, macOS transport and release-bundle staging and validation. The benchmarks print operation durations for release CI; they are development performance signals, not W12 exit evidence.
        """#)

        DocText("Library surface").docHeading(1).tocID("library-surface")

        DocText(#"""
        `TarwinPackaging` exposes `validateTrainPublication` for release CI and the `TrainPublicationValidationError` cases a caller can present. The report carries the kernel architecture established by boot-set artifact validation. `validateTrainPackage` is the end-to-end artifact gate; `validateTrainPackageArtifact` is that same gate together with the package size and whole-object digest validation itself verified. macOS transport validation returns validation reports carrying the complete artifact digest established by the validating pass, so evidence construction cannot accidentally bind bytes replaced after validation.
        """#)

        DocText(#"""
        The reproducible archive surface is `packTrainPublication`, `verifyTrainPackage` and `extractTrainPackage`. Metadata discovery uses `emitTrainReleaseMetadata`, `verifyTrainReleaseMetadata`, `checkTrainReleaseMetadata` and the `encodeTrainReleaseMetadata`/`decodeTrainReleaseMetadata` codec. Update discovery planning uses `updatePath(release:running:)` for the metadata form of the signed section 29 update-path decision, `planTrainReleaseDownload(release:holding:volumeReplaceable:)` for the exact delta-or-whole-image edition question before object transfer, and `planTrainReleaseUpdate(release:running:holding:)` for the composed newer-train, target-slot, replaceability, update-path and edition decision. Catalog discovery uses `makeTrainReleaseCatalog`, `emitTrainReleaseCatalog`, `verifyTrainReleaseCatalog`, `checkTrainReleaseCatalog` and the `encodeTrainReleaseCatalog`/`decodeTrainReleaseCatalog` codec.
        """#)

        DocText(#"""
        Mirror upload and distribution use `stageTrainMirrorLayout` and `validateTrainMirrorLayout` for the exact pre-upload object tree; `stageTrainMirrorRelease` and `validateTrainMirrorRelease` for the complete document tree carrying `catalog.trc`, per-release metadata and object payloads, including the complete-tree byte count and transcript digest validation evidence consumes; `validateTrainMirror` and the host-side `TrainMirrorConnection` for the served-mirror distribution gate; `validateTrainMirrorDiscovery` for the served discovery-document chain of `catalog.trc` and per-release metadata; `validateTrainMirrorSite` for the complete served mirror channel across every release prefix, metadata document and object payload; and `fetchTrainMirrorPackage` for reconstructing the canonical train package archive from a served mirror under installation trust, including mirrors published below a non-root document tree.
        """#)

        DocText(#"""
        Recovery media use `stageTrainRecoveryMedia` and `validateTrainRecoveryMedia` for the carried-media layout, `stageBootableRecoveryMedia` and `validateBootableRecoveryMedia` for authenticated bootable recovery media, `stageBootableRecoveryVolumeImage` and `validateBootableRecoveryVolumeImage` for the exact reproducible raw FAT recovery artifact, and `stageBootableRecoveryDiskImage` and `validateBootableRecoveryDiskImage` for the exact reproducible GPT-partitioned physical recovery artifact. The `validateTrainRecoveryMediaArtifact`, `validateBootableRecoveryMediaArtifact` and `validateBootableRecovery*ImageArtifact` forms return the complete tree transcript or image size and digest established by exact comparison for validation evidence.
        """#)

        DocText(#"""
        Complete release artifacts use `stageTrainReleaseLayout` and `validateTrainReleaseLayout` for the self-contained release layout carrying both recovery image forms and its canonical inventory codec; `stageMacOSTrainReleaseArchive` and `validateMacOSTrainReleaseArchive` for the macOS-native ZIP64 transport, plus `materializeMacOSTrainReleaseArchive` for atomically returning that transport to its authenticated layout; `stageMacOSTrainReleaseDiskImage` and `validateMacOSTrainReleaseDiskImage` for the attachable read-only UDIF transport, plus `materializeMacOSTrainReleaseDiskImage` for the same authenticated materialization path; and `stageTrainReleaseBundle` and `validateTrainReleaseBundle` for the atomic layout/ZIP64/UDIF release family and its mixed-artifact validation. The `encodeTrainReleaseBundleInventory`/`decodeTrainReleaseBundleInventory` codec is the canonical TRB1 family inventory boundary.
        """#)

        DocText(#"""
        Validation audit uses the `make*ValidationEvidence` constructors for packages, layouts, macOS transports, bundles, carried and bootable recovery media, recovery volume/disk images, exact local and served mirror object payloads, served discovery documents and complete local or served mirror-release populations; `emitTrainValidationEvidence` for atomic no-overwrite output; `verifyTrainValidationEvidence` and `checkTrainValidationEvidence` for retained-record parsing and exact reproduction; and the `encodeTrainValidationEvidence`/`decodeTrainValidationEvidence` codec for canonical TVV format-version-1 and format-version-2 records.
        """#)

        DocText("Command surfaces").docHeading(1).tocID("command-surfaces")

        DocText(#"""
        `tarwin-package-check` validates an already materialized publication directory. `tarwin-package-pack` owns artifact production and validation: packing, extraction, archive validation, metadata and catalog emission/checking, mirror staging and checking, carried and bootable recovery media, recovery volume and disk images, release layouts, macOS transports and materialization, release bundles, offline validation-evidence emission and reproduction, served-mirror validation and canonical mirror reconstruction.
        """#)

        DocText(#"""
        Trust options are intentionally explicit on commands that authenticate installation objects. At least one release or platform root and at least one boot-driver member are required. The boot drivers are installation policy in load order. `certified` admits only Tessera release signers; `standard` also admits user-platform train signers. Supplying the train's signed revocation member is the production configuration; when omitted, validation uses an empty revocation list of the train being validated. `--security-floor` is the operator's anti-rollback floor and `--now` is the validation instant used by certificate and train policy.
        """#)

        DocText(#"""
        Command success output is a report for automation and operators; contract violations go to standard error with a nonzero exit. This behavior is part of the release command-line pipeline evidence: repeated archive composition and envelope attachment are byte-identical, and refusals do not silently produce partial artifacts.
        """#)
    }
}
