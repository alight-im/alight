import DocKit

/// Release-package validation, train archives and recovery-media contracts.
///
/// Converted from the first half of `tessera-packages/tarwin/packaging/README.md`.
/// The markdown original remains canonical until the DocKit pipeline renders
/// this tree end-to-end; do not delete it yet.
@DocPage(title: "Tarwin release packaging", path: "tarwin/packaging")
enum PackagingGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin release packaging is the independent validation boundary release automation runs before a train directory is served, copied to carried media or transformed into one of the distribution artifacts. `tarwin-train-publish` writes the objects a device downloads, but publication and installation are separate trust boundaries. The packaging package validates the complete layout rather than sampling it, and its rules live in portable library code rather than shell so the same validation runs in macOS, Linux and Windows-hosted release tooling.
        """#)

        DocText(#"""
        The evidence boundary matters: release-package validation proves that artifacts authenticate and satisfy their distribution layout contract. It does not prove that the contained train boots everywhere, and it is not release acceptance. Tarwin remains release-blocked until the reference-ISA conformance suites and performance gates are accepted.
        """#)

        DocText("Publication validation").docHeading(1).tocID("publication-validation")

        DocText(#"""
        `tarwin-package-check` validates a complete publication directory. Boot-set archives `BOOT-A.TIR` and `BOOT-B.TIR` and their detached signatures `BOOT-A.SIG` and `BOOT-B.SIG` authenticate exactly as a device authenticates them, against caller-supplied enrolled roots and the caller's boot-driver inventory. Each kernel image also carries its own signature by the boot set's signer.
        """#)

        DocText(#"""
        Each boot-set archive verifies as a complete native-image artifact: the kernel, early executables, LibTessera and every policy-selected driver are well-formed Tessera-profile images of the roles the boot-set inventory assigns them. Slots A and B must carry the same kernel architecture.
        """#)

        DocText(#"""
        Every `TRAIN-A.MAN` and `TRAIN-B.MAN` is exactly one signed manifest. Its signature fits the update transport's capacity, and the manifest names the boot-set archive and detached signature beside it by size and SHA-256. The manifests, authenticated boot-set claims, kernel digest, security version, target system root, signed kernel/firmware/tarboot change facts and 52-train window agree across both slots and every edition. Update behavior is therefore a property of the train, never of whichever delta spelling release distribution happened to choose.
        """#)

        DocText(#"""
        Each `IMAGE-A.TDL` and `IMAGE-B.TDL` pair is byte-identical, has exactly the size and SHA-256 its manifests name, is a well-formed system delta stream and carries the target head record whose SHA-256 is the target root. Every `FROM-<base root>` edition directory names the nonzero base root of the manifests it contains; the zero root is not a delta edition because the whole image already lives at the publication root. Root editions are whole images from the empty volume.
        """#)

        DocText(#"""
        Incomplete `*.partial` publication objects are rejected. The publication namespace is exact: every entry is one of the train objects the layout names or a well-formed `FROM-<base root>` edition directory, every object is a regular file rather than a link or special file, and foreign or nested publication entries are rejected before authentication.
        """#)

        DocText(#"""
        Validation reads each image object in one streaming pass and rereads only small metadata sectors; it does not hold a system image in memory. `LargePublicationBenchmarkTests` validates a multi-megabyte pair and prints throughput, so release CI has an operation-level performance signal.
        """#)

        DocCode(#"""
        tarwin-package-check --publication <directory> \
          --release-root <root certificate DER> \
          --boot-driver <archive member path> [--boot-driver <path>...] \
          [--platform-root <root certificate DER>] [--trust certified|standard] \
          [--revocations <revocation member>] [--now <unix seconds>] \
          [--security-floor <version>] [--evidence <validation.tvv>]
        """#, language: "sh")

        DocText(#"""
        At least one enrolled root and one boot-driver member are required. The boot drivers are installation policy in load order, exactly as `tarboot` requires. When `--revocations` is absent the check uses an empty revocation list of the train being validated; supplying the train's signed revocation member is the production configuration. An explicit TRV1 member is train-bound evidence and is rejected unless its embedded train is exactly the train being validated. `standard` admits user-platform train signers in addition to Tessera release signers; `certified` admits only release signers. The command exits nonzero and names the first contract violation. On success it prints the train, target system root, security version, signed update-path facts, train-window count and validated edition count. With `--evidence` it atomically writes `train-publication` TVV evidence. That record's subject is the canonical object-tree binding validation itself established across every boot object, signature, manifest and slot image; it never reopens mutable publication objects after validation.
        """#)

        DocText("Train package archives").docHeading(1).tocID("train-package-archives")

        DocText(#"""
        `tarwin-package-pack` produces the single-file artifact release automation ships: one canonical archive of the validated publication directory.
        """#)

        DocCode(#"""
        tarwin-package-pack pack --publication <directory> --output <archive>
        tarwin-package-pack verify --package <archive>
        tarwin-package-pack contents --package <archive>
        tarwin-package-pack extract --package <archive> --directory <directory>
        """#, language: "sh")

        DocText(#"""
        The TPK1 format is reproducible: the same publication bytes pack to the same archive bytes on every host and every run. Entries are ordered by path bytes, form one filesystem namespace in which no file record may also be a directory component of another record, and no timestamps, permissions or host paths enter the output. New archives use format version 2: each distinct object size/SHA-256 identity is stored once in the order its first record appears, and later records of byte-identical objects alias that extent. A train's `IMAGE-A.TDL` and `IMAGE-B.TDL` are byte-identical by the publication contract, as are their delta-edition counterparts, so the transport archive does not carry every system image twice; extraction still writes both slot objects independently. Archives produced before this contract, format version 1 with one concatenated object per record, remain readable and are checked by the same digest rules.
        """#)

        DocText(#"""
        The header carries the train version, security version and target system root decoded from the publication's root manifest, so the artifact is self-describing without trusting its filename. A 32-byte SHA-256 trailer over every preceding byte is the artifact's digest; release metadata names the artifact by it and reproduction is checked against it. Object paths are portable relative names with no dot components or host separators, so extraction can never write outside its target directory. The archive namespace is byte-exact: on a case-insensitive or normalizing host filesystem, extraction refuses object or parent paths the host would resolve onto one another rather than merging two archive entries or putting a child below the wrong logical parent. Extraction refuses a directory that already exists.
        """#)

        DocText(#"""
        Publication and mirror trees are enumerated component by component rather than through a host path spelling: a nested directory always receives the archive's `/` separator on every host, while a literal backslash in a POSIX filename remains part of that one filename and is rejected or reported foreign instead of becoming a false directory boundary.
        """#)

        DocText(#"""
        Packing hashes each publication object once and copies each distinct object identity once in streaming passes. The copy pass independently hashes the bytes reaching the artifact and abandons it when a stored publication object changes between those passes, so the index never names bytes other than the ones the package carries. Verification checks the trailer and every stored object extent's digest in one sequential pass over the archive's bytes without holding an image in memory; aliased records share that digest proof because the index binds them to the same size and SHA-256 identity. The authenticated pass rereads the bounded header and index it hashes instead of trusting the separate structural parse, so replacing either small record between parsing and verification is a changed-archive failure rather than evidence for bytes that never formed one archive.
        """#)

        DocText(#"""
        `pack` refuses incomplete `*.partial` objects, non-regular publication entries and directories whose `TRAIN-A.MAN` is not one decodable train manifest. Archive, metadata and extraction outputs must not already exist, including as a symbolic link whose target is absent: output bytes are written under a temporary sibling and moved into place only when complete, with file artifacts synchronized before that rename, so failure never replaces or exposes a partial artifact.
        """#)

        DocText("End-to-end archive authentication").docHeading(1).tocID("archive-authentication")

        DocText(#"""
        `verify` proves an archive's bytes are the bytes its index names and `tarwin-package-check` proves a publication directory authenticates under installation trust, but neither alone is the release gate. A mirror ships the archive, so the question is whether the artifact itself, unpacked, is a train a device may install. `tarwin-package-pack validate` closes that loop.
        """#)

        DocCode(#"""
        tarwin-package-pack validate --package <archive> [--evidence <validation.tvv>] \
          (--release-root <root certificate DER> | --platform-root <der>)... \
          --boot-driver <archive member path>... \
          [--trust certified|standard] [--revocations <revocation member>] \
          [--now <unix seconds>] [--security-floor <version>]
        """#, language: "sh")

        DocText(#"""
        Extraction itself verifies the archive end to end before one object is written; a tampered object never reaches authentication. The single pass into a private temporary directory, removed on every path, is all the archive I/O the gate needs, and the extraction is validated exactly as `tarwin-package-check` validates a served publication, with the same trust options. Finally the archive's self-describing header is cross-checked against what the signed manifests inside it claim, so an artifact that misdescribes its train is rejected. Because the archive format carries objects without authenticating the layout, an incomplete publication still packs; this validation is the gate that keeps such an artifact from distribution.
        """#)

        DocText("Carried-media layout").docHeading(1).tocID("carried-media")

        DocText(#"""
        Recovery does not read the package archive: it reads the ten whole-image objects of slots A and B from `EFI/TARWIN/TRAIN` on FAT media, under their 8.3 names (`TRAIN-A.MAN`, `TRAIN-A.SIG`, `BOOT-A.TIR`, `BOOT-A.SIG` and `IMAGE-A.TDL`, then the same five for B). `tarwin-package-pack media` turns an authenticated archive into that install layout as an ordinary directory tree a macOS release host can copy onto FAT media with the system tools.
        """#)

        DocCode(#"""
        tarwin-package-pack media --package <archive> --output <media-root> \
          (--release-root <root certificate DER> | --platform-root <der>)... \
          --boot-driver <archive member path>... \
          [--trust certified|standard] [--revocations <revocation member>] \
          [--now <unix seconds>] [--security-floor <version>]
        tarwin-package-pack mediacheck --package <archive> --media <media-root> \
          (--release-root <root certificate DER> | --platform-root <der>)... \
          --boot-driver <archive member path>... \
          [--trust certified|standard] [--revocations <revocation member>] \
          [--now <unix seconds>] [--security-floor <version>]
        """#, language: "sh")

        DocText(#"""
        The archive authenticates end to end before one output byte is staged. The output root must not exist; objects are written under a temporary sibling and the tree moves into place only when all ten objects are complete, so a failed staging never appears as a partial media root. `mediacheck` validates the archive again and compares every carried object byte for byte against its authenticated contents.
        """#)

        DocText(#"""
        Foreign entries in the train directory reject the medium, except `.DS_Store` and `._*` metadata names macOS itself adds when FAT media are browsed or copied; recovery never interprets those names. Delta editions stay in the archive and metadata: carried recovery media use only whole images, as the update transport contract requires. Every carried object must fit FAT's file-size limit below 4 GiB; a train whose whole image is larger remains publishable over HTTP but is refused for carried media rather than producing a layout FAT cannot represent.
        """#)

        DocText("Bootable recovery media").docHeading(1).tocID("bootable-media")

        DocText(#"""
        The train payload alone is not bootable recovery media. tarboot also opens `EFI/TARWIN/BOOT-RECOVERY.TIR` and `EFI/TARWIN/BOOT-RECOVERY.SIG` on the recovery volume; those are a separately signed recovery boot set, not objects copied from the A/B train. `bootmedia` authenticates that supplied pair under the same enrolled roots, revocation state, trust policy, driver inventory and security floor as the train package, requires the kernel image's own signature to verify under the same signer class as the boot-set archive, admits the pair only when its signed boot configuration selects the recovery path (slot 2), verifies the recovery pair's complete native-image artifact contract and requires its kernel architecture to be the train's. It then stages the pair beside the authenticated whole-image train. `bootmediacheck` performs the same authentication and checks the complete medium byte for byte.
        """#)

        DocCode(#"""
        tarwin-package-pack bootmedia --package <archive> --output <media-root> \
          --recovery-boot-set <archive> --recovery-signature <signature> \
          (--release-root <root certificate DER> | --platform-root <der>)... \
          --boot-driver <archive member path>... \
          [--trust certified|standard] [--revocations <revocation member>] \
          [--now <unix seconds>] [--security-floor <version>]
        tarwin-package-pack bootmediacheck --package <archive> --media <media-root> \
          --recovery-boot-set <archive> --recovery-signature <signature> \
          (--release-root <root certificate DER> | --platform-root <der>)... \
          --boot-driver <archive member path>... \
          [--trust certified|standard] [--revocations <revocation member>] \
          [--now <unix seconds>] [--security-floor <version>]
        """#, language: "sh")

        DocText(#"""
        `bootmediacheck` accepts only the exact Tarwin namespace recovery uses: `BOOT-RECOVERY.TIR`, `BOOT-RECOVERY.SIG` and the `TRAIN` directory under `EFI/TARWIN`, with the same macOS metadata tolerance as the train directory. Other objects, a recovery pair that differs by one byte, a non-recovery boot set or an output root that already exists all fail closed. Staging remains atomic: cryptographic authentication completes before output bytes are copied and the finished directory moves into place only after every object is complete.
        """#)

        DocText("Bootable recovery volume images").docHeading(1).tocID("recovery-volume-images")

        DocText(#"""
        `bootimage` turns the same authenticated inputs into the release artifact a host can write directly to recovery media: one raw whole-disk FAT volume image, formatted natively by the package. No host formatting tool, partition tool, timestamps or machine-specific serial numbers enter the artifact. The image is FAT16 when that geometry carries the authenticated objects and FAT32 when it does not; in both cases the type is the one the FAT cluster-count rule states. EFI firmware reads the volume from sector zero, which is the whole-disk recovery layout tarboot's UEFI media uses.
        """#)

        DocCode(#"""
        tarwin-package-pack bootimage --package <archive> --output <volume-image> \
          --recovery-boot-set <archive> --recovery-signature <signature> \
          (--release-root <root certificate DER> | --platform-root <der>)... \
          --boot-driver <archive member path>... \
          [--trust certified|standard] [--revocations <revocation member>] \
          [--now <unix seconds>] [--security-floor <version>]
        tarwin-package-pack bootimagecheck --package <archive> --image <volume-image> \
          [--evidence <validation.tvv>] \
          --recovery-boot-set <archive> --recovery-signature <signature> \
          (--release-root <root certificate DER> | --platform-root <der>)... \
          --boot-driver <archive member path>... \
          [--trust certified|standard] [--revocations <revocation member>] \
          [--now <unix seconds>] [--security-floor <version>]
        """#, language: "sh")

        DocText(#"""
        The package and recovery boot set authenticate before the output file is created. The image is formatted and populated under a temporary sibling name, synchronized through the FAT implementation's own clean-volume ordering and moved into place only when complete. Because allocation order, timestamps, volume serial, file order and geometry are fixed by the authenticated input, packing the same release on any host produces the same image bytes. `bootimagecheck` authenticates the inputs again, validates the image's whole FAT structure with Tarwin's read-only implementation, requires exactly the recovery namespace and compares every object byte for byte. It then reproduces the deterministic image implied by the authenticated inputs and requires the presented artifact to be exactly those bytes, so foreign slack, allocation-order bytes or a merely equivalent foreign FAT spelling cannot pass. The comparison pass itself establishes the artifact digest validation evidence binds.
        """#)

        DocText("Partitioned physical recovery disk images").docHeading(1).tocID("recovery-disk-images")

        DocText(#"""
        `bootimage` is the bare whole-disk FAT volume tarboot's QEMU recovery media uses. Physical removable media are normally partitioned: firmware discovers the recovery volume as an EFI system partition through the disk's partition table. `bootdisk` produces that physical-media artifact without a host partitioning or formatting tool: one deterministic protective-MBR/GPT disk image containing exactly one EFI System Partition, with the authenticated recovery volume formatted inside it.
        """#)

        DocCode(#"""
        tarwin-package-pack bootdisk --package <archive> --output <disk-image> \
          --recovery-boot-set <archive> --recovery-signature <signature> \
          (--release-root <root certificate DER> | --platform-root <der>)... \
          --boot-driver <archive member path>... \
          [--trust certified|standard] [--revocations <revocation member>] \
          [--now <unix seconds>] [--security-floor <version>]
        tarwin-package-pack bootdiskcheck --package <archive> --image <disk-image> \
          [--evidence <validation.tvv>] \
          --recovery-boot-set <archive> --recovery-signature <signature> \
          (--release-root <root certificate DER> | --platform-root <der>)... \
          --boot-driver <archive member path>... \
          [--trust certified|standard] [--revocations <revocation member>] \
          [--now <unix seconds>] [--security-floor <version>]
        """#, language: "sh")

        DocText(#"""
        The disk uses 512-byte GPT logical sectors, a protective MBR, primary and backup GPTs and one partition beginning on a 1 MiB boundary. The partition is exactly the deterministic FAT volume's size and is the disk's only defined partition; bytes between the primary GPT and that partition are zero. Disk and partition identifiers are derived from the authenticated target system root rather than random or host state, so packing one release on any host produces the same image bytes while different system contents do not share a disk identity. As with the bare image, authentication completes before the staging file is created, the inner volume is synchronized before the GPTs are written, and the finished image moves into place only after the complete disk is synchronized.
        """#)

        DocText(#"""
        `bootdiskcheck` authenticates the inputs again, requires the exact disk size, protective MBR, primary and backup headers and entry arrays, rejects nonzero padding or foreign partition-table bytes, validates the inner FAT structure and compares every recovery object byte for byte. It then reproduces the deterministic GPT image implied by the authenticated inputs and requires exact byte equality, so a valid but non-canonical partition table or volume spelling is not the release artifact and foreign boot code, an extra partition or filesystem slack cannot hide in a passing image.
        """#)
    }
}
