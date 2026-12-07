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
        Existing outputs are never replaced. The early existence check rejects the common conflict, including a dangling symbolic link, and the publication rename itself uses the host's atomic no-replace namespace operation on macOS, Linux and Windows rather than trusting that check after concurrent output can race it. An output conflict is part of the contract rather than a convenience overwrite, because release automation must not lose the only copy of a previously authenticated artifact or mistake a stale artifact for the one just produced. Private staging directories are removed on failure; an operator-visible output appears only after authentication and production complete.
        """#)

        DocText("Evidence interpretation").docHeading(1).tocID("evidence-interpretation")

        DocText(#"""
        `verify` is archive integrity evidence: it proves the archive's stored object extents and trailer agree with its index. `validate` is end-to-end artifact evidence: it extracts only after that integrity proof, validates the extracted publication under installation trust and cross-checks the archive header against the signed manifests. `metacheck` and `catalogcheck` are reproduction evidence for small discovery records. `releasecheck`, transport checks and bundle checks are layout, transport and family evidence respectively. `mirrorcheck`, `mirrordiscoverycheck` and `mirrorsitecheck` are post-upload evidence that the bytes a device would actually fetch are the authenticated bytes. Readers of the format-bounded TRM1, TRC1, TRL1, TVV and TVE1 small objects bound input before allocation rather than allowing a host file's size to decide memory use.
        """#)

        DocText(#"""
        None of these gates is target boot acceptance. They do not prove the train boots on QEMU or hardware, that section 34 suites pass or that performance gates are met. Conversely, a boot-tested train is not releasable until these packaging gates pass: release automation needs both evidence classes and must not read one as the other.
        """#)

        DocText("Machine-readable validation evidence").docHeading(1).tocID("validation-evidence")

        DocText(#"""
        Offline artifact-validation commands and the post-upload served-mirror gates, including initial and return-path mirror-fetch validation, can retain a successful result as one canonical TVV record with `--evidence`. `tarwin-package-check` uses the same audit boundary for the exact publication tree before packing. New validation emits TVV format version 3, a fixed-width digest-trailered audit record: it names the operation, train, kernel architecture, security facts, validation instant, anti-rollback floor and root/driver/revocation populations; carries the target root, kernel digest, validation subject size and digest; binds one digest of the complete semantic validation report plus one digest of the exact ordered installation-policy inputs; and carries exact lineage digests for the authenticated publication object tree and, where the operation consumes one, the exact recovery archive/signature pair. Operations whose input boundary is one TPK1 package also carry that exact package object (size plus whole-object digest including the trailer), while catalog-population operations use the same extension fields for their train population. It is audit and reproduction evidence, not installation trust and not a signature. Complete mirror-release and served mirror-site validation additionally bind the catalog-ordered train-population count and digest plus the aggregate effective-revocation byte count. TVV format versions 1 and 2 predate exact lineage binding; they remain decodable so `evidencecheck` can reproduce historical retained records byte for byte after revalidating the artifact, but new successful validation does not emit them.
        """#)

        DocText(#"""
        For a train package, macOS transport or recovery image the subject is the artifact's whole byte object. Exact publication validation instead binds the canonical framed path, size and object-digest transcript validation established while authenticating boot objects and manifests and comparing each image pair; its byte count covers every publication object and no publication object is reopened after validation. Train-package evidence uses the size and digest the archive validation pass itself proved rather than reopening the mutable input afterward. ZIP64 validation likewise hashes the exact local-record, object, central-directory and end-record sequence it checks and extracts, while UDIF validation hashes the ordered media, XML and trailer bytes whose checksums and structure it checks. Recovery volume and disk-image validation reproduce the deterministic artifact authenticated inputs imply and hash the presented image during that exact comparison pass. Served mirror-fetch evidence uses the complete TPK1 object's size and whole-object SHA-256, including its digest trailer, that the exact retained-archive comparison proved; TRM1's pre-trailer metadata identity remains bound in the outcome rather than becoming the artifact subject. That outcome also binds canonical metadata, the authenticated publication, transfer population and archive format spelling. Carried and bootable recovery-media validation similarly hash a canonical framed path, size and byte transcript during the same streaming comparison that proves every media byte equal to its authenticated input; ignored macOS metadata never enters that transcript. Evidence therefore comes from validation reports that carry the artifact or transcript digest, never from a second open of a mutable path. For a release layout the subject is the canonical TRL1 inventory and for a bundle the canonical TRB1 inventory. An exact local mirror payload has no inventory object, so its subject is the canonical extracted-tree digest whose framed path, size and byte transcript extraction established while writing the authenticated objects and validation carried across byte-for-byte comparison; its byte count is the aggregate compared object bytes. A complete mirror release uses the same no-reread principle at the document-root boundary: its subject transcript frames every catalog, metadata and publication-object path, size and digest in canonical order, with object digests carried from the authenticated extraction that exact validation compared byte for byte. Served-mirror evidence uses the digests the post-upload comparisons carried: payload evidence binds the exact object-tree transcript, discovery evidence binds the complete served catalog/metadata document pair, and site evidence binds the complete served document tree. The record stays small while remaining tied to the object digests validation established. Evidence input is bounded before allocation to one byte past the largest canonical TVV record, so a foreign large file cannot become a memory-sized input merely because it carries the record magic. Evidence output is atomic and never overwrites an existing audit record.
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
        `evidencecheck` is deliberately not a digest-only shortcut. It decodes the retained record, chooses the artifact, exact publication tree or served-mirror input required by the operation stored inside it, runs the complete validation again under the explicitly supplied policy, reconstructs the evidence and requires exact structural equality. Served discovery and explicit-prefix mirror-fetch evidence use `--discovery-prefix` so that input cannot be confused with the repeated `--release-prefix`/`--package` source pairs of complete-site evidence; catalog-selected mirror-fetch evidence instead takes only `--host` and the retained package because the architecture and anti-rollback floor it rechecks are bound inside the evidence itself. The validation instant and security floor recorded in the evidence are reused unless explicitly overridden; roots, trust class, revocation bytes and boot drivers remain explicit operator inputs. A stale artifact, changed publication object or changed served byte, wrong operation, deliberately wrong validation instant or floor, changed root order, changed driver order or changed revocation member fails closed. Legacy mirror-fetch records predate the whole-object package binding and used TRM1's pre-trailer metadata identity as their subject; exact reproduction keeps that historical subject spelling while the complete modern validation still establishes the whole-object digest internally.
        """#)

        DocText("Validation evidence sets").docHeading(2).tocID("validation-evidence-sets")

        DocText(#"""
        TVE1 is the self-contained population form of that audit evidence. `evidenceset` decodes every supplied TVV record, strictly orders the canonical records by their bytes, embeds them complete in one digest-trailered artifact and publishes it atomically without replacing an existing output. Input filenames, input order and host paths do not enter the artifact. The fixed 4096-entry bound keeps decoding proportional to the audit contract rather than hostile input. Empty and oversized populations are malformed, and an exact duplicate record is refused rather than deduplicated because repetition usually means one validation was supplied twice while another gate was omitted.
        """#)

        DocCode(#"""
        tarwin-package-pack evidenceset --output <validation.tve> \
          --evidence-input <validation.tvv> [--evidence-input <validation.tvv>]...
        tarwin-package-pack evidencesetverify --evidence-set <validation.tve>
        tarwin-package-pack evidencesetcheck --evidence-set <validation.tve> \
          --evidence-input <validation.tvv> [--evidence-input <validation.tvv>]...
        tarwin-package-pack evidencesetgate --evidence-set <validation.tve> \
          --require <operation> [--require <operation>]...
        tarwin-package-pack evidencesetmirrorgate --evidence-set <validation.tve>
        """#, language: "sh")

        DocText(#"""
        `evidencesetverify` structurally decodes one artifact and prints the records it binds. `evidencesetcheck` decodes the artifact and the complete input population and requires exact canonical reproduction. Every embedded TVV record is itself decoded as canonical, entry order and record boundaries are strict, trailing bytes are impossible and the outer SHA-256 trailer binds the whole artifact. The set proves exactly which successful validation records were retained together; it is still audit and reproduction evidence rather than installation trust or a signature, and `evidencecheck` remains the operation that reruns the validations themselves.
        """#)

        DocText(#"""
        Structural retention is necessary but not sufficient for a release gate: a directory-sized collection of valid records can still omit one required validation, carry an additional stale validation or mix trains and policies. `evidencesetgate` therefore evaluates the immutable TVE1 artifact against an explicit exact operation population supplied with repeated `--require` options. The operation spellings are stable machine tokens such as `train-publication`, `train-package`, `release-layout`, `macos-archive`, `release-bundle` and `served-mirror-site`; the command does not infer requirements from the evidence that happens to be present. Every required operation must occur exactly once, no other operation may occur, distinct records for one operation are ambiguous rather than redundant, and multi-train mirror-population evidence cannot be flattened into a single-train release gate. When mirror records cover exactly one train, their release-prefix population bindings must still be identical: equal printable first-train facts alone could otherwise mix different catalog namespaces. Across the population the train, kernel architecture, target root, kernel digest, security facts, validation instant, trust class, exact train-publication lineage and canonical installation-policy digest must agree. Operations that consume one TPK1 package must carry one identical exact package object, preventing canonical format-version-1 and version-2 containers of one byte-identical publication from being mixed as one gate. Operations that authenticate recovery media must also carry one identical exact recovery-object lineage. Legacy records without lineage cannot satisfy a release evidence gate even when each record individually decodes. A pipeline that will use this gate therefore passes one explicit `--now` to every validation it intends to combine; independent wall-clock instants are different policies even when every validation succeeds. The result is a typed refusal or one coherent report; it does not alter the TVE1 artifact or create another audit format.
        """#)

        DocText(#"""
        Mirror publication has a second exact evidence shape because its subject is a catalog population rather than one train. `evidencesetmirrorgate` requires exactly one `mirror-release` record and one `served-mirror-site` record, with no additional operation. Both must carry population evidence, their population counts and canonical train-population digests must be identical, their exact first-publication lineage digests and complete document-tree subjects must be identical, and their first-train facts and installation-policy digests must agree. This binds the pre-upload complete mirror tree and the post-upload served mirror to one catalog state: independently valid evidence for two different generations, architectures or release-prefix populations fails closed. The gate accepts multi-train catalogs because the population digest, not the first train's printable fields, is the semantic binding; it still never treats the printable first entry as a sample of otherwise unexamined evidence.
        """#)

        DocText("Parallelism and scale").docHeading(1).tocID("parallelism-scale")

        DocText(#"""
        Large-object operations stream. Publication validation reads each image object in one pass and rereads only small metadata sectors; archive packing hashes once and copies each distinct object identity once; archive verification reads the archive sequentially; mirror comparison streams the mirror response and authenticated object together. The implementation does not hold a system image in memory.
        """#)

        DocText(#"""
        Independent release-layout production and checking lanes run in parallel where the contract permits it. Package and metadata emission run beside recovery-image generation, reproduction checking uses the same two lanes, and the six whole-object inventory hashes use the host's processors. Multi-release mirror extraction, authentication and metadata derivation likewise run in parallel bounded to the host's processor count. Served-mirror object comparison and package reconstruction also transfer independent publication objects in parallel, with complete-site validation flattening every release into one canonical object sequence so release tails do not serialize. Object workers claim that sequence dynamically rather than receiving fixed contiguous partitions, so one large object or long release occupies only its own worker while the others keep draining the queue; each worker still reuses a device-transport connection across the same-slot, same-prefix objects it claims and writes only disjoint object state. A stored object failure closes the shared claim gate, so no worker starts a later object that cannot change the canonical first failure; transfers already in flight finish so their results remain ordered evidence. Results collect in the serial contract's canonical order, so artifact bytes, reports and first failure identity do not depend on scheduling.
        """#)

        DocText(#"""
        Operation-level benchmarks are part of the package's evidence. `LargePublicationBenchmarkTests` covers publication validation throughput, `TrainPackageArchiveTests` large packing throughput, `TrainReleaseMetadataTests` maximum-edition metadata emission, decoding and update planning, `MirrorValidationTests` staging, layout validation, maximum-edition served-object transfer duration and worker-bounded connection reuse, `MirrorFetchTests` maximum-edition explicit-prefix and catalog-selected package reconstruction, worker-bounded connection reuse and return-path validation duration, `MirrorReleaseTests` complete mirror trees and parallel multi-train work, `MirrorSiteTests` complete served-site validation, `TrainReleaseCatalogTests` the maximum catalog population, `TrainValidationEvidenceTests` maximum-population mirror-release evidence construction, `TrainValidationEvidenceSetTests` maximum-population set canonicalisation and exact gate scanning, `ParallelSourcesTests` dynamic object-queue scheduling, failure-claim cutoff and maximum-object throughput, and `RecoveryMediaTests` recovery media, disk image, release layout, macOS transport and release-bundle staging and validation. The benchmarks print operation durations for release CI; they are development performance signals, not W12 exit evidence.
        """#)

        DocText("Library surface").docHeading(1).tocID("library-surface")

        DocText(#"""
        `TarwinPackaging` exposes `validateTrainPublication` for release CI and the `TrainPublicationValidationError` cases a caller can present. The report carries the kernel architecture established by boot-set artifact validation and the exact publication object-tree binding established by the validating pass. `validateTrainPackage` is the end-to-end artifact gate; `validateTrainPackageArtifact` is that same gate together with the package size and whole-object digest validation itself verified. macOS transport validation returns validation reports carrying the complete artifact digest established by the validating pass, so evidence construction cannot accidentally bind bytes replaced after validation.
        """#)

        DocText(#"""
        The reproducible archive surface is `packTrainPublication`, `verifyTrainPackage` and `extractTrainPackage`. Metadata discovery uses `emitTrainReleaseMetadata`, `verifyTrainReleaseMetadata`, `checkTrainReleaseMetadata` and the `encodeTrainReleaseMetadata`/`decodeTrainReleaseMetadata` codec. Update discovery planning uses `updatePath(release:running:)` for the metadata form of the signed section 29 update-path decision, `planTrainReleaseDownload(release:holding:volumeReplaceable:)` for the exact delta-or-whole-image edition question before object transfer, and `planTrainReleaseUpdate(release:running:holding:)` for the composed newer-train, target-slot, replaceability, update-path and edition decision. Catalog discovery uses `makeTrainReleaseCatalog`, `emitTrainReleaseCatalog`, `verifyTrainReleaseCatalog`, `checkTrainReleaseCatalog` and the `encodeTrainReleaseCatalog`/`decodeTrainReleaseCatalog` codec.
        """#)

        DocText(#"""
        Mirror upload and distribution use `stageTrainMirrorLayout` and `validateTrainMirrorLayout` for the exact pre-upload object tree; `stageTrainMirrorRelease` and `validateTrainMirrorRelease` for the complete document tree carrying `catalog.trc`, per-release metadata and object payloads, including the complete-tree byte count and transcript digest validation evidence consumes; `validateTrainMirror` and the host-side `TrainMirrorConnection` for the served-mirror distribution gate; `validateTrainMirrorDiscovery` for the served discovery-document chain of `catalog.trc` and per-release metadata; `validateTrainMirrorSite` for the complete served mirror channel across every release prefix, metadata document and object payload; `fetchTrainMirrorPackage` for reconstructing the canonical train package archive from a served mirror under installation trust, including mirrors published below a non-root document tree; `validateTrainMirrorPackageFetch` for proving a retained archive byte for byte against the mirror's current canonical reconstruction without mutating that archive; `fetchSelectedTrainMirrorPackage` for catalog-driven reconstruction; and `validateSelectedTrainMirrorPackageFetch` for repeating catalog selection, reconstruction and byte comparison as one audit operation.
        """#)

        DocText(#"""
        Recovery media use `stageTrainRecoveryMedia` and `validateTrainRecoveryMedia` for the carried-media layout, `stageBootableRecoveryMedia` and `validateBootableRecoveryMedia` for authenticated bootable recovery media, `stageBootableRecoveryVolumeImage` and `validateBootableRecoveryVolumeImage` for the exact reproducible raw FAT recovery artifact, and `stageBootableRecoveryDiskImage` and `validateBootableRecoveryDiskImage` for the exact reproducible GPT-partitioned physical recovery artifact. The `validateTrainRecoveryMediaArtifact`, `validateBootableRecoveryMediaArtifact` and `validateBootableRecovery*ImageArtifact` forms return the complete tree transcript or image size and digest established by exact comparison for validation evidence.
        """#)

        DocText(#"""
        Complete release artifacts use `stageTrainReleaseLayout` and `validateTrainReleaseLayout` for the self-contained release layout carrying both recovery image forms and its canonical inventory codec; `stageMacOSTrainReleaseArchive` and `validateMacOSTrainReleaseArchive` for the macOS-native ZIP64 transport, plus `materializeMacOSTrainReleaseArchive` for atomically returning that transport to its authenticated layout; `stageMacOSTrainReleaseDiskImage` and `validateMacOSTrainReleaseDiskImage` for the attachable read-only UDIF transport, plus `materializeMacOSTrainReleaseDiskImage` for the same authenticated materialization path; and `stageTrainReleaseBundle` and `validateTrainReleaseBundle` for the atomic layout/ZIP64/UDIF release family and its mixed-artifact validation. The `encodeTrainReleaseBundleInventory`/`decodeTrainReleaseBundleInventory` codec is the canonical TRB1 family inventory boundary.
        """#)

        DocText(#"""
        Validation audit uses the `make*ValidationEvidence` constructors for packages, layouts, macOS transports, bundles, carried and bootable recovery media, recovery volume/disk images, exact local and served mirror object payloads, served discovery documents, explicit and catalog-selected served mirror package-fetch return paths and complete local or served mirror-release populations; `emitTrainValidationEvidence` for atomic no-overwrite output; `verifyTrainValidationEvidence` and `checkTrainValidationEvidence` for retained-record parsing and exact reproduction; and the `encodeTrainValidationEvidence`/`decodeTrainValidationEvidence` codec for canonical TVV format-version-1, version-2 and lineage-bound version-3 records. Evidence populations use `makeTrainValidationEvidenceSet`, atomic `emitTrainValidationEvidenceSet`, `verifyTrainValidationEvidenceSet`, `checkTrainValidationEvidenceSet` and the `encodeTrainValidationEvidenceSet`/`decodeTrainValidationEvidenceSet` codec for the self-contained canonical TVE1 artifact. Exact single-train release-population validation uses `validateTrainValidationEvidenceGate`, exact local/served mirror-population validation uses `validateTrainMirrorValidationEvidenceGate`, and `trainValidationEvidenceOperationToken` with `parseTrainValidationEvidenceOperation` is the stable machine-token boundary release automation shares with the command line.
        """#)

        DocText("Command surfaces").docHeading(1).tocID("command-surfaces")

        DocText(#"""
        `tarwin-package-check` validates an already materialized publication directory. `tarwin-package-pack` owns artifact production and validation: packing, extraction, archive validation, metadata and catalog emission/checking, mirror staging and checking, carried and bootable recovery media, recovery volume and disk images, release layouts, macOS transports and materialization, release bundles, offline validation-evidence emission, reproduction and exact-population gate evaluation, served-mirror validation and canonical mirror reconstruction.
        """#)

        DocText(#"""
        Trust options are intentionally explicit on commands that authenticate installation objects. At least one release or platform root and at least one boot-driver member are required. The boot drivers are installation policy in load order. `certified` admits only Tessera release signers; `standard` also admits user-platform train signers. Supplying the train's signed revocation member is the production configuration; when omitted, validation uses an empty revocation list of the train being validated. `--security-floor` is the operator's anti-rollback floor and `--now` is the validation instant used by certificate and train policy.
        """#)

        DocText(#"""
        Command success output is a report for automation and operators; contract violations go to standard error with a nonzero exit. This behavior is part of the release command-line pipeline evidence: repeated archive composition and envelope attachment are byte-identical, and refusals do not silently produce partial artifacts.
        """#)
    }
}
