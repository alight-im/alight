import DocKit

/// Release packaging validation for Tarwin trains.
///
/// Converted from `tessera-packages/tarwin/packaging/README.md`. The conversion preserves the source prose, tables, links
/// and command blocks as DocKit markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "packaging", path: "tarwin/release-packaging")
enum ReleasePackaging {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Release packaging validation for Tarwin trains.

        `tarwin-train-publish` writes the objects a device downloads, but publication
        and installation are separate trust boundaries. This package is the independent
        check release automation runs before a directory is served or copied to carried
        media. It validates the complete layout rather than sampling it:

        - `BOOT-A.TIR`, `BOOT-A.SIG`, `BOOT-B.TIR` and `BOOT-B.SIG` authenticate as a
          device authenticates them, against caller-supplied enrolled roots and the
          caller's boot-driver inventory.
        - Each kernel image carries its own signature by the boot set's signer.
        - Each boot-set archive verifies as a complete native-image artifact: the
          kernel, early executables, LibTessera and every policy-selected driver are
          well-formed Tessera-profile images of the roles the boot-set inventory
          assigns them, and slots A and B carry the same kernel architecture.
        - Every `TRAIN-A.MAN`/`TRAIN-B.MAN` is exactly one signed manifest, its
          signature fits the update transport's capacity, and the manifest names the
          boot-set archive and detached signature beside it by size and SHA-256.
        - The manifests, authenticated boot-set claims, kernel digest, security
          version, target system root, signed kernel/firmware/tarboot change facts and
          52-train window agree across both slots and every edition.
        - Each `IMAGE-A.TDL` and `IMAGE-B.TDL` pair is byte-identical, has exactly the
          size and SHA-256 its manifests name, is a well-formed system delta stream,
          and carries the target head record whose SHA-256 is the target root.
        - Every `FROM-<base root>` edition directory names the nonzero base root of
          the manifests it contains. Root editions are whole images from the empty
          volume.
        - Incomplete `*.partial` publication objects are rejected.
        - The publication namespace is exact: every entry is one of the train objects
          the layout names or a well-formed `FROM-<base root>` edition directory, every
          object is a regular file rather than a link or special file, and foreign or
          nested publication entries are rejected before authentication.

        Validation reads each image object in one streaming pass and rereads only small
        metadata sectors; it does not hold a system image in memory.
        `LargePublicationBenchmarkTests` validates a multi-megabyte pair and prints
        throughput, so release CI has an operation-level performance signal.
        """#)

        DocText("Command").docHeading(1).tocID("command")

        DocMarkdown(#"""
        ```
        tarwin-package-check --publication <directory> \
          --release-root <root certificate DER> \
          --boot-driver <archive member path> [--boot-driver <path>...] \
          [--platform-root <root certificate DER>] [--trust certified|standard] \
          [--revocations <revocation member>] [--now <unix seconds>] \
          [--security-floor <version>] [--evidence <validation.tvv>]
        ```

        At least one enrolled root and one boot-driver member are required. The boot
        drivers are installation policy in load order, exactly as `tarboot` requires.
        When `--revocations` is absent the check uses an empty revocation list of the
        train being validated; supplying the train's signed revocation member is the
        production configuration. An explicit TRV1 member is train-bound evidence: it
        is rejected unless its embedded train is exactly the train being validated.
        `standard` admits user-platform train signers in
        addition to Tessera release signers; `certified` admits only release signers.

        The command exits nonzero and names the first contract violation. On success it
        prints the train, target system root, security version, signed update-path
        facts, train-window count and validated edition count. With `--evidence` it
        also atomically writes operation `train-publication` TVV evidence whose subject
        is the exact object tree validation itself authenticated; the evidence pass
        never reopens the mutable publication objects.
        """#)

        DocText("Train package archives").docHeading(1).tocID("train-package-archives")

        DocMarkdown(#"""
        `tarwin-package-pack` produces the single-file artifact release automation
        ships: one canonical archive of the validated publication directory.

        ```
        tarwin-package-pack pack --publication <directory> --output <archive>
        tarwin-package-pack verify --package <archive>
        tarwin-package-pack contents --package <archive>
        tarwin-package-pack extract --package <archive> --directory <directory>
        ```

        The format (`TPK1`, documented at the top of `TrainPackageArchive.swift`) is
        reproducible: the same publication bytes pack to the same archive bytes on
        every host and every run. Entries are ordered by path bytes and no
        timestamps, permissions or host paths enter the output. New archives use
        format version 2: each distinct object size/SHA-256 identity is stored once
        in the order its first record appears, and later records of byte-identical
        objects alias that extent. A train's `IMAGE-A.TDL` and `IMAGE-B.TDL` are
        byte-identical by the publication contract, as are their delta-edition
        counterparts, so the transport archive does not carry every system image
        twice; extraction still writes both slot objects independently. Archives
        produced before this contract, format version 1 with one concatenated object
        per record, remain readable and are checked by the same digest rules. The
        header carries the train version, security version and target system root
        decoded from the publication's root manifest, so the artifact is
        self-describing without trusting its filename. A 32-byte SHA-256 trailer
        over every preceding byte is the artifact's digest; release metadata names
        the artifact by it and reproduction is checked against it. Object paths are
        portable relative names with no dot components or host separators, so
        extraction can never write outside its target directory. The archive
        namespace is byte-exact: on a case-insensitive or normalizing host
        filesystem, extraction refuses object or parent paths the host would resolve
        onto one another rather than merging two archive entries or putting a child
        below the wrong logical parent. Extraction refuses a directory that already
        exists. Publication and mirror trees are enumerated
        component by component rather than through a host path spelling: a nested
        directory always receives the archive's `/` separator on every host, while a
        literal backslash in a POSIX filename remains part of that one filename and
        is rejected or reported foreign instead of becoming a false directory
        boundary.

        Packing hashes each publication object once and copies each distinct object
        identity once in streaming passes. The copy pass independently hashes the
        bytes reaching the artifact and abandons it when a stored publication object
        changes between those passes, so the index never names bytes other than the
        ones the package carries. Verification checks the trailer and every stored
        object extent's digest in one sequential pass over the archive's bytes
        without holding an image in memory; aliased records share that digest proof
        because the index binds them to the same size and SHA-256 identity. The
        authenticated pass rereads the bounded header and index it hashes instead of
        trusting the separate structural parse, so replacing either small record
        between parsing and verification is a changed-archive failure rather than
        evidence for bytes that never formed one archive. `pack` refuses incomplete
        `*.partial` objects, non-regular publication entries and directories whose
        `TRAIN-A.MAN` is not one decodable train manifest. Archive, metadata and
        extraction outputs must not already exist: output bytes are written under a
        temporary sibling and moved into place only when complete, with file
        artifacts synchronized before that rename, so failure never replaces or
        exposes a partial artifact.
        """#)

        DocText("End-to-end archive authentication").docHeading(1).tocID("end-to-end-archive-authentication")

        DocMarkdown(#"""
        `verify` proves an archive's bytes are the bytes its index names and
        `tarwin-package-check` proves a publication directory authenticates under
        installation trust, but neither alone is the release gate: a mirror ships
        the archive, so the question is whether the artifact itself, unpacked, is a
        train a device may install. `tarwin-package-pack validate` closes that loop.

        ```
        tarwin-package-pack validate --package <archive> \
          (--release-root <root certificate DER> | --platform-root <der>)...
          --boot-driver <archive member path>...
          [--trust certified|standard] [--revocations <revocation member>]
          [--now <unix seconds>] [--security-floor <version>]
        ```

        Extraction itself verifies the archive end to end before one object is
        written - a tampered object never reaches authentication - so the single
        pass into a private temporary directory (removed on every path) is all the
        archive I/O the gate needs, and the extraction is validated
        exactly as `tarwin-package-check` validates a served publication, with the
        same trust options. Finally the archive's self-describing header is
        cross-checked against what the signed manifests inside it claim, so an
        artifact that misdescribes its train is rejected. Because the archive
        format carries objects without authenticating the layout, an incomplete
        publication still packs; this validation is the gate that keeps such an
        artifact from distribution.
        """#)

        DocText("Carried-media layout").docHeading(1).tocID("carried-media-layout")

        DocMarkdown(#"""
        Recovery does not read the package archive: it reads the ten whole-image
        objects of slots A and B from `EFI/TARWIN/TRAIN` on FAT media, under their
        8.3 names (`TRAIN-A.MAN`, `TRAIN-A.SIG`, `BOOT-A.TIR`, `BOOT-A.SIG` and
        `IMAGE-A.TDL`, then the same five for B). `tarwin-package-pack media` turns
        an authenticated archive into that install layout as an ordinary directory
        tree a macOS release host can copy onto FAT media with the system tools.

        ```
        tarwin-package-pack media --package <archive> --output <media-root> \
          (--release-root <root certificate DER> | --platform-root <der>)...
          --boot-driver <archive member path>...
          [--trust certified|standard] [--revocations <revocation member>]
          [--now <unix seconds>] [--security-floor <version>]
        tarwin-package-pack mediacheck --package <archive> --media <media-root> \
          [--evidence <validation.tvv>] \
          (--release-root <root certificate DER> | --platform-root <der>)...
          --boot-driver <archive member path>...
          [--trust certified|standard] [--revocations <revocation member>]
          [--now <unix seconds>] [--security-floor <version>]
        ```

        The archive authenticates end to end before one output byte is staged. The
        output root must not exist; objects are written under a temporary sibling
        and the tree moves into place only when all ten objects are complete, so a
        failed staging never appears as a partial media root. `mediacheck` validates
        the archive again and compares every carried object byte for byte against
        its authenticated contents. Foreign entries in the train directory reject
        the medium, except `.DS_Store` and `._*` metadata names macOS itself adds
        when FAT media are browsed or copied; recovery never interprets those names.
        Delta editions stay in the archive and metadata: carried recovery media use
        only whole images, as the update transport contract requires. Every carried
        object must fit FAT's file-size limit (below 4 GiB); a train whose whole
        image is larger remains publishable over HTTP but is refused for carried
        media rather than producing a layout FAT cannot represent.
        """#)

        DocText("Bootable recovery media").docHeading(1).tocID("bootable-recovery-media")

        DocMarkdown(#"""
        The train payload alone is not bootable recovery media. tarboot also opens
        `EFI/TARWIN/BOOT-RECOVERY.TIR` and `EFI/TARWIN/BOOT-RECOVERY.SIG` on the
        recovery volume; those are a separately signed recovery boot set, not objects
        copied from the A/B train. `bootmedia` authenticates that supplied pair under
        the same enrolled roots, revocation state, trust policy, driver inventory and
        security floor as the train package, requires the kernel image's own
        signature to verify under the same signer class as the boot-set archive,
        admits the pair only when its signed boot configuration selects the recovery
        path (slot 2), verifies the recovery pair's complete native-image artifact
        contract and requires its kernel architecture to be the train's, and then
        stages it beside the authenticated whole-image train. `bootmediacheck`
        performs the same authentication and checks the complete medium byte for
        byte.

        ```
        tarwin-package-pack bootmedia --package <archive> --output <media-root> \
          --recovery-boot-set <archive> --recovery-signature <signature> \
          (--release-root <root certificate DER> | --platform-root <der>)...
          --boot-driver <archive member path>...
          [--trust certified|standard] [--revocations <revocation member>]
          [--now <unix seconds>] [--security-floor <version>]
        tarwin-package-pack bootmediacheck --package <archive> --media <media-root> \
          [--evidence <validation.tvv>] \
          --recovery-boot-set <archive> --recovery-signature <signature> \
          (--release-root <root certificate DER> | --platform-root <der>)...
          --boot-driver <archive member path>...
          [--trust certified|standard] [--revocations <revocation member>]
          [--now <unix seconds>] [--security-floor <version>]
        ```

        `bootmediacheck` accepts only the exact Tarwin namespace recovery uses:
        `BOOT-RECOVERY.TIR`, `BOOT-RECOVERY.SIG` and the `TRAIN` directory under
        `EFI/TARWIN`, with the same macOS metadata tolerance as the train directory.
        Other objects, a recovery pair that differs by one byte, a non-recovery boot
        set, or an output root that already exists all fail closed. Staging remains
        atomic: cryptographic authentication completes before output bytes are copied
        and the finished directory moves into place only after every object is
        complete.
        """#)

        DocText("Bootable recovery volume images").docHeading(1).tocID("bootable-recovery-volume-images")

        DocMarkdown(#"""
        `bootimage` turns the same authenticated inputs into the release artifact a
        host can write directly to recovery media: one raw whole-disk FAT volume
        image, formatted natively by the package. No host formatting tool, partition
        tool, timestamps or machine-specific serial numbers enter the artifact. The
        image is FAT16 when that geometry carries the authenticated objects and FAT32
        when it does not; in both cases the type is the one the FAT cluster-count rule
        states. EFI firmware reads the volume from sector zero, which is the
        whole-disk recovery layout tarboot's UEFI media uses.

        ```
        tarwin-package-pack bootimage --package <archive> --output <volume-image> \
          --recovery-boot-set <archive> --recovery-signature <signature> \
          (--release-root <root certificate DER> | --platform-root <der>)...
          --boot-driver <archive member path>...
          [--trust certified|standard] [--revocations <revocation member>]
          [--now <unix seconds>] [--security-floor <version>]
        tarwin-package-pack bootimagecheck --package <archive> --image <volume-image> \
          [--evidence <validation.tvv>] \
          --recovery-boot-set <archive> --recovery-signature <signature> \
          (--release-root <root certificate DER> | --platform-root <der>)...
          --boot-driver <archive member path>...
          [--trust certified|standard] [--revocations <revocation member>]
          [--now <unix seconds>] [--security-floor <version>]
        ```

        The package and recovery boot set authenticate before the output file is
        created. The image is formatted and populated under a temporary sibling name,
        synchronized through the FAT implementation's own clean-volume ordering, and
        moved into place only when complete. Because allocation order, timestamps,
        volume serial, file order and geometry are fixed by the authenticated input,
        packing the same release on any host produces the same image bytes.
        `bootimagecheck` authenticates the inputs again, validates the image's whole
        FAT structure with Tarwin's read-only implementation, requires exactly the
        recovery namespace and compares every object byte for byte. It then
        reproduces the deterministic image implied by those authenticated inputs in a
        private temporary directory and requires the presented artifact to be exactly
        those bytes. Foreign files, foreign slack or allocation bytes, a dirty or
        malformed volume, a changed object, a merely equivalent foreign FAT spelling
        and an existing output path all fail closed. The exact comparison pass also
        establishes the image size and whole-object digest used by validation
        evidence, so evidence never reopens the mutable image after validation.
        """#)

        DocText("Partitioned physical recovery disk images").docHeading(1).tocID("partitioned-physical-recovery-disk-images")

        DocMarkdown(#"""
        `bootimage` is the bare whole-disk FAT volume tarboot's QEMU recovery media
        uses. Physical removable media are normally partitioned: firmware discovers
        the recovery volume as an EFI system partition through the disk's partition
        table. `bootdisk` produces that physical-media artifact without a host
        partitioning or formatting tool: one deterministic protective-MBR/GPT disk
        image containing exactly one EFI System Partition, with the authenticated
        recovery volume formatted inside it.

        ```
        tarwin-package-pack bootdisk --package <archive> --output <disk-image> \
          --recovery-boot-set <archive> --recovery-signature <signature> \
          (--release-root <root certificate DER> | --platform-root <der>)...
          --boot-driver <archive member path>...
          [--trust certified|standard] [--revocations <revocation member>]
          [--now <unix seconds>] [--security-floor <version>]
        tarwin-package-pack bootdiskcheck --package <archive> --image <disk-image> \
          [--evidence <validation.tvv>] \
          --recovery-boot-set <archive> --recovery-signature <signature> \
          (--release-root <root certificate DER> | --platform-root <der>)...
          --boot-driver <archive member path>...
          [--trust certified|standard] [--revocations <revocation member>]
          [--now <unix seconds>] [--security-floor <version>]
        ```

        The disk uses 512-byte GPT logical sectors, a protective MBR, primary and
        backup GPTs and one partition beginning on a 1 MiB boundary. The partition is
        exactly the deterministic FAT volume's size and is the disk's only defined
        partition; bytes between the primary GPT and that partition are zero. Disk
        and partition identifiers are derived from the authenticated target system
        root rather than random or host state, so packing one release on any host
        produces the same image bytes while different system contents do not share a
        disk identity. As with the bare image, authentication completes before the
        staging file is created, the inner volume is synchronized before the GPTs
        are written, and the finished image moves into place only after the complete
        disk is synchronized.

        `bootdiskcheck` authenticates the inputs again, requires the exact disk size,
        protective MBR, primary and backup headers and entry arrays, rejects nonzero
        padding or foreign partition-table bytes, validates the inner FAT structure
        and compares every recovery object byte for byte. It then reproduces the
        deterministic GPT image implied by the authenticated inputs and requires the
        presented artifact to be exactly those bytes. A valid but non-canonical
        partition table or volume spelling is therefore not the release artifact, and
        foreign boot code, an extra partition or nonzero filesystem slack cannot hide
        in a passing image. As with the bare volume image, the comparison pass itself
        establishes the artifact size and digest validation evidence binds.
        """#)

        DocText("Complete release layouts").docHeading(1).tocID("complete-release-layouts")

        DocMarkdown(#"""
        `release` turns one authenticated train package and one authenticated recovery
        boot-set pair into the self-contained directory release automation ships:

        - `train.tpk`, the canonical TPK1 package archive;
        - `train.trm`, the canonical TRM1 release metadata reproduced from it;
        - `recovery.img`, the deterministic bootable FAT recovery volume image;
        - `recovery-disk.img`, the deterministic GPT-partitioned physical recovery
          disk image carrying that same volume as its EFI System Partition;
        - `recovery.tir` and `recovery.sig`, the exact authenticated recovery boot-set
          pair inside those images; and
        - `release.trl`, a canonical TRL1 inventory binding the train and security
          version plus the size and whole-object SHA-256 of the six artifacts.

        ```
        tarwin-package-pack release --package <archive> --output <release-directory> \
          --recovery-boot-set <archive> --recovery-signature <signature> \
          (--release-root <root certificate DER> | --platform-root <der>)...
          --boot-driver <archive member path>...
          [--trust certified|standard] [--revocations <revocation member>]
          [--now <unix seconds>] [--security-floor <version>]
        tarwin-package-pack releasecheck --release <release-directory> \
          (--release-root <root certificate DER> | --platform-root <der>)...
          --boot-driver <archive member path>...
          [--trust certified|standard] [--revocations <revocation member>]
          [--now <unix seconds>] [--security-floor <version>]
        ```

        The package artifact is repacked from the authenticated extraction rather than
        reopening the input path after validation; because each supported TPK1 format
        version is canonical those are the same bytes without a
        time-of-check/time-of-use gap. Packages newly packed by this tooling use
        format version 2; release staging preserves whichever supported canonical
        version its input carries, and exact validation reproduces that same version
        so a historical format-version-1 release remains checkable rather than being
        rejected merely for predating shared extents. The recovery boot-set
        pair is copied from the bytes that authenticated, not reread from their input
        paths. All output is written below a temporary sibling and moved into place
        only after every artifact and the inventory are complete. A TRL1 inventory
        (format version 2) is small and canonical (its format is documented at the top
        of `TrainReleaseLayout.swift`); its own trailing SHA-256 makes a tampered
        inventory self-evident, while its whole-object digests bind the larger
        artifacts before validation.

        `releasecheck` needs only the release directory plus installation trust: the
        recovery pair authenticates from the layout itself, the recovery volume and
        physical disk images are validated byte for byte against that authenticated
        pair and train, the package authenticates as an installable train, and every
        deterministic artifact must reproduce byte for byte from the authenticated
        extraction: a merely equivalent foreign FAT geometry, GPT layout, object order
        or archive spelling is not the release artifact. Foreign objects reject the
        layout, except `.DS_Store` and `._*` metadata names macOS itself adds when a
        directory is browsed or copied.
        The exact namespace is otherwise fixed, so release automation cannot
        accidentally ship a stale or unrelated file beside the train. Staging one
        input twice produces the same bytes for every artifact and the inventory on
        every host. Artifact production and checking are parallel where the contract
        is independent: package/metadata emission runs beside recovery-image
        generation, reproduction checking uses the same two lanes, and the six
        whole-object inventory hashes use the host's processors. Results are still
        collected in the serial contract's order, the first failure identity is
        unchanged, and parallelism never makes a partial output publishable; only the
        wall time of staging and `releasecheck` changes.
        """#)

        DocText("macOS transport archives").docHeading(1).tocID("macos-transport-archives")

        DocMarkdown(#"""
        The release directory is the install contract, but macOS user-mode tools
        move directories poorly: Finder copies can add metadata files and ordinary
        file transfer does not preserve one artifact boundary. `macosarchive` turns
        an authenticated release layout into one canonical ZIP64 archive that Finder,
        Archive Utility and `ditto` unpack natively. The transport is uncompressed
        ZIP64: compression is not part of the install contract, and storing members
        keeps every transported byte exactly the authenticated artifact byte without
        depending on a host compression implementation.

        ```
        tarwin-package-pack macosarchive --release <release-directory> --output <zip> \
          (--release-root <root certificate DER> | --platform-root <der>)...
          --boot-driver <archive member path>...
          [--trust certified|standard] [--revocations <revocation member>]
          [--now <unix seconds>] [--security-floor <version>]
        tarwin-package-pack macosarchivecheck --release-archive <zip> \
          (--release-root <root certificate DER> | --platform-root <der>)...
          --boot-driver <archive member path>...
          [--trust certified|standard] [--revocations <revocation member>]
          [--now <unix seconds>] [--security-floor <version>]
        ```

        Emission validates the complete release layout before writing. Each artifact
        is then streamed once into the archive while its SHA-256 is recomputed and
        checked against the authenticated inventory, so a file replaced after
        validation cannot ride through the copy. `release.trl` is encoded from that
        inventory rather than reread. Entries are exactly the six release artifacts
        followed by the inventory, in that order, at the archive root. There are no
        directory entries, comments, padding, permissions, extra fields beyond ZIP64
        sizing, data descriptors, multiple disks or host timestamps: the fixed
        1980-01-01 ZIP date is used and every member is a stored ZIP64 record. One
        input therefore produces one byte sequence on every host. Output is staged
        under a temporary sibling and moved into place only after the complete
        central directory and end records are synchronized.

        `macosarchivecheck` first requires that exact canonical ZIP64 spelling,
        including entry order, record placement and end records, then extracts into
        a private temporary directory while checking every member's CRC-32 and
        validates the extraction exactly as `releasecheck` validates a release
        layout. ZIP CRCs are transport integrity only; installation trust still
        comes from the signed train and recovery boot-set validation. Foreign or
        reordered entries, trailing bytes, a tampered member and noncanonical ZIP
        spelling all fail closed.
        """#)

        DocText("macOS release disk images").docHeading(1).tocID("macos-release-disk-images")

        DocMarkdown(#"""
        `macosimage` is the macOS-native attachable form of the same complete release
        layout. It emits one read-only uncompressed UDIF image. The UDIF media bytes
        are a deterministic MBR-partitioned disk whose single FAT16 or FAT32 volume
        carries exactly the six release artifacts followed by `release.trl` at the
        volume root, in canonical order. The volume is formatted by this package with
        epoch timestamps; no host disk-image, partition or formatting tool is part of
        production, so one authenticated release produces one byte sequence on every
        host.

        ```
        tarwin-package-pack macosimage --release <release-directory> --output <release.dmg> \
          (--release-root <root certificate DER> | --platform-root <der>)...
          --boot-driver <archive member path>...
          [--trust certified|standard] [--revocations <revocation member>]
          [--now <unix seconds>] [--security-floor <version>]
        tarwin-package-pack macosimagecheck --release-disk-image <release.dmg> \
          (--release-root <root certificate DER> | --platform-root <der>)...
          --boot-driver <archive member path>...
          [--trust certified|standard] [--revocations <revocation member>]
          [--now <unix seconds>] [--security-floor <version>]
        ```

        The image uses one uncompressed UDIF block run over the whole MBR disk. Its
        CRC-32 data, block and master checksums make transport corruption detectable
        by macOS, but those checksums are not installation trust. Staging validates
        the release first and then re-checks every artifact digest in the same pass
        that copies it into the volume; `release.trl` is encoded from the validated
        inventory rather than reread. Output is written to a temporary sibling,
        synchronized and moved into place only when complete, never replacing an
        existing output.

        `macosimagecheck` fails closed on any noncanonical byte spelling: malformed
        or nonexact UDIF XML/trailer/checksums, nonzero pre-partition padding,
        foreign MBR partitions, malformed FAT structure, missing/duplicate/foreign
        root entries, or unexpected filesystem state. It extracts the exact root
        namespace into a private temporary directory and validates it exactly as
        `releasecheck` validates a release layout, requires that the release
        inventory imply the same deterministic FAT geometry, partition table and disk
        length, and then reproduces the deterministic UDIF artifact that
        authenticated layout implies. The presented image must equal that
        reproduction byte for byte. Finder metadata, foreign filesystem slack,
        allocation-order variation or any other write cannot therefore be accepted as
        a Tarwin release image. The exact comparison pass establishes the
        whole-artifact size and digest validation evidence binds.
        """#)

        DocText("Materializing macOS transports").docHeading(1).tocID("materializing-macos-transports")

        DocMarkdown(#"""
        The two macOS transports are convenient to move, but installation automation
        consumes the release layout. Unpacking either one with a general-purpose host
        tool would separate transport decoding from the installation-trust validation
        that gives the bytes meaning. `macosarchivematerialize` and
        `macosimagematerialize` close that return path: they decode the canonical
        transport into a private sibling of the caller's output, validate that exact
        tree end to end as a release layout, synchronize it and rename it into place
        only after authentication succeeds.

        ```
        tarwin-package-pack macosarchivematerialize --release-archive <zip> --output <release-directory> \
          (--release-root <root certificate DER> | --platform-root <der>)...
          --boot-driver <archive member path>...
          [--trust certified|standard] [--revocations <revocation member>]
          [--now <unix seconds>] [--security-floor <version>]
        tarwin-package-pack macosimagematerialize --release-disk-image <release.dmg> --output <release-directory> \
          (--release-root <root certificate DER> | --platform-root <der>)...
          --boot-driver <archive member path>...
          [--trust certified|standard] [--revocations <revocation member>]
          [--now <unix seconds>] [--security-floor <version>]
        ```

        Archive materialization enforces the same canonical ZIP64 spelling and entry
        CRCs as `macosarchivecheck` while writing the private tree. Disk-image
        materialization enforces the same canonical UDIF, MBR, FAT, object-namespace,
        inventory-implied geometry and exact artifact-reproduction checks as
        `macosimagecheck`. In both cases the output path must not already exist;
        malformed, tampered or unauthentic input leaves no operator-visible release
        directory and removes its private staging tree. Because the result is the
        authenticated layout itself, it can be checked again with `releasecheck`,
        packed into either transport byte-for-byte by the canonical staging
        operations, or used directly by installation automation without trusting the
        transport channel or host unpacker.
        """#)

        DocText("Release bundles").docHeading(1).tocID("release-bundles")

        DocMarkdown(#"""
        Release CI ships the install layout and its two macOS transports as one
        family. Validating `release/`, `release.zip` and `release.dmg` separately
        proves that each artifact is authentic, but not that all three belong to the
        same train: a valid transport from an older or otherwise different release
        would pass its own check beside the wrong layout. `releasebundle` and
        `releasebundlecheck` close that release-assembly gap.

        ```
        tarwin-package-pack releasebundle --package <archive> --output <bundle> \
          --recovery-boot-set <archive> --recovery-signature <signature> \
          (--release-root <root certificate DER> | --platform-root <der>)...
          --boot-driver <archive member path>...
          [--trust certified|standard] [--revocations <revocation member>]
          [--now <unix seconds>] [--security-floor <version>]
        tarwin-package-pack releasebundlecheck --release-bundle <bundle> \
          (--release-root <root certificate DER> | --platform-root <der>)...
          --boot-driver <archive member path>...
          [--trust certified|standard] [--revocations <revocation member>]
          [--now <unix seconds>] [--security-floor <version>]
        ```

        The bundle root carries exactly `release/` (the complete TRL1 release
        layout), `release.zip` (its canonical ZIP64 transport), `release.dmg` (its
        canonical UDIF transport) and `release.trb` (the canonical TRB1 family
        inventory). TRB1 is a fixed-width digest-trailered record naming the train,
        security version and target system root and carrying the size and
        whole-object SHA-256 of `release/release.trl`, `release.zip` and
        `release.dmg` in that fixed order. It gives release automation one small
        machine-readable boundary for the assembled family without parsing either
        macOS transport; its digests are transport evidence, never installation
        trust. Staging authenticates the package and recovery pair before the layout
        is written, then produces both transports from that same staged layout in
        parallel. Neither transport revalidates the just-staged layout from scratch
        during production; their object copies still recompute and enforce the
        authenticated inventory digests, so a replaced artifact cannot ride into
        either output. The three inventory object hashes are computed in parallel
        after transport production, `release.trb` is written as one synchronized
        small object, and the whole bundle is staged below a private sibling,
        synchronized and renamed only when all four outputs are complete.

        `releasebundlecheck` first validates `release/` exactly as `releasecheck`,
        then validates the archive and disk image end to end in parallel. The
        authenticated release report inside each transport must equal the layout's
        report exactly, including train, security version, recovery boot-set facts
        and the complete TRL1 inventory. A mixed family therefore fails closed even
        when every artifact is individually a valid Tarwin release. Validation then
        decodes the canonical TRB1 record, requires its train facts to be the
        authenticated layout's and compares every size and whole-object digest with
        a streaming pass over the object it names. A substituted, truncated or
        repointed inventory fails even when the artifacts themselves authenticate.
        Foreign, missing or wrongly typed bundle entries fail before validation;
        `.DS_Store` and `._*` names at the bundle root are ignored as macOS metadata
        because bundle consumers never interpret them. The transports remain
        transport forms rather than additional install artifacts: installation trust
        still comes only from the signed train and recovery boot set inside
        `release/`.
        """#)

        DocText("Train release metadata").docHeading(1).tocID("train-release-metadata")

        DocMarkdown(#"""
        `tarwin-package-pack metadata` produces the small canonical object release
        automation publishes beside the archive (`TRM1` format version 3, documented
        at the top of `TrainReleaseMetadata.swift`): the train, its security version,
        target system root, kernel architecture, kernel and system call table
        digests, the package's own digest and size, the signed kernel/firmware/tarboot
        change facts and 52-train window that decide the section 29 update path, and
        every image edition with its base root, size and digest. A mirror or device
        learns what an update decision needs without downloading the archive; in
        particular it never offers an update artifact for the wrong kernel
        architecture and can tell live activation, soft reboot and firmware reboot
        input apart before object transfer. The first edition record is always the
        whole-image edition, because section 29.1 makes it the fallback when no delta
        from the inactive snapshot is published. At most 52 nonzero delta editions
        follow, the UP-071 signed-train-window bound; the same bound is a publication
        validation failure before edition objects are read and a metadata-emission
        refusal even for an archive packed without publication validation, not merely
        a publisher convention. A `FROM-<zero root>` directory is never a delta
        edition: the whole image already lives at the publication root.

        ```
        tarwin-package-pack metadata --package <archive> --output <metadata>
        tarwin-package-pack metacheck --package <archive> --metadata <metadata>
        ```

        Emission verifies the archive end to end first, then decodes the signed
        manifests of both slots and every edition the archive carries and
        cross-checks them against that slot's archived objects. Every object
        derivation consumes is re-proved against the exact size and digest the
        verified index gives it, so replacing a boot set or manifest after
        verification cannot carry facts the authenticated bytes never contained. A
        manifest whose claimed boot-set archive, detached signature, kernel member
        digest, image size or image digest is not what the archive carries never
        becomes metadata.
        Because TRM1 names one image digest for an edition, the slot manifests must
        describe one train and their image objects must bind to the same size and
        digest; a missing or divergent slot-B object is not metadata emission can
        overlook. The kernel architecture and kernel digest are read from both
        boot-set kernel images and emission refuses the archive when they differ.
        Every edition's manifests must also carry the root train's window and
        kernel/firmware/tarboot change facts: a delta whose signed update behavior
        differs from the whole image's would otherwise make the activation path depend
        on which edition a device happened to select. The record is reproducible -
        one archive, one byte sequence on every host -
        so release automation checks reproduction with `metacheck`, which
        byte-compares a served pair. Emission never replaces an existing output and
        publishes the record by rename only after its complete bytes are synchronized.
        Metadata binds digests, update-path facts and the architecture only;
        authenticating the signatures against enrolled roots remains
        `tarwin-package-check`'s contract.

        Three library operations consume the discovery evidence without making it
        trust. `updatePath(release:running:)` is the metadata form of the signed
        manifest's section 29 update-path rule and is parity-tested against it.
        `planTrainReleaseDownload(release:holding:volumeReplaceable:)` applies the
        section 29.1 edition rule before object transfer: use the delta whose base is
        the inactive slot's published root when the release carries it, otherwise use
        the whole-image fallback, refusing that fallback when formatting the volume
        would destroy the running system image.
        `planTrainReleaseUpdate(release:running:holding:)` composes those rules with
        the update service's target-slot and train-not-newer boundaries, deriving
        whole-volume replaceability from `RunningSystem.imageSlot` rather than
        trusting a separate caller answer. The signed manifest remains the authority
        when the object is downloaded and installed.
        """#)

        DocText("Train release catalogs").docHeading(1).tocID("train-release-catalogs")

        DocMarkdown(#"""
        One mirror normally offers more than one train and may offer the same train
        for several kernel architectures. `TRC1` is the small canonical discovery
        record `catalog.trc` at that mirror root: each entry names a release prefix,
        copies the train, security version, kernel architecture, target system root,
        package size and digest a client needs for first selection, and binds the
        exact size and SHA-256 of the canonical `TRM1` object at `<prefix>train.trm`.
        The train object tree `mirrorstage` produces is published at
        `<prefix>objects/`; that object-tree prefix is what a device's
        `HttpTrainSource` is configured with. Discovery therefore never requires
        downloading every train package before architecture and anti-rollback
        selection.

        ```
        tarwin-package-pack catalog --output <catalog> \
          --release-prefix <path> --metadata <trm> \
          [--release-prefix <path> --metadata <trm>]...
        tarwin-package-pack catalogcheck --catalog <catalog> \
          --release-prefix <path> --metadata <trm> \
          [--release-prefix <path> --metadata <trm>]...
        ```

        Release prefixes are URL paths, never host paths: they start and end with
        `/`, use ASCII letters, digits, `-`, `.`, `_` or `~` inside non-empty path
        components and reject `.` and `..` components. Prefixes are disjoint
        publication namespaces: one prefix may not nest inside another, because every
        prefix owns the fixed `train.trm` and `objects/` names and overlap would make
        foreign-object validation ambiguous. Entries are independent of input order
        and canonicalize to kernel architecture ascending, then train version
        descending, then prefix bytes. One catalog is one linear channel:
        a release prefix may appear once, an architecture and train pair may appear
        once, one train carries the same security version on every architecture,
        and an older entry may not carry a higher security version than a newer
        entry for the same architecture. The
        record's trailing SHA-256 makes substitution self-evident, while
        `catalogcheck` derives the catalog from the same metadata objects again and
        requires the complete bytes to reproduce. Catalog emission never replaces
        an existing output and publishes by rename only after its bytes are
        synchronized.

        A catalog is discovery evidence, not installation trust. Its metadata
        digests bind TRM1 bytes and TRM1 binds package bytes; authenticating the
        train signer against enrolled roots remains the package validation gate.
        """#)

        DocText("Catalog-driven release selection").docHeading(1).tocID("catalog-driven-release-selection")

        DocMarkdown(#"""
        TRC1 also has a consuming half. `mirrorselect` fetches only the two bounded
        discovery documents: the canonical catalog at the document root, then the
        metadata of the newest entry for the requested kernel architecture that
        satisfies the security floor. The metadata is accepted only when its size
        and SHA-256 are the entry's exact binding and its decoded train, security
        version, architecture, system root and package identity match the entry.
        Releases of other architectures, absent entries, unmet security floors,
        malformed catalogs and unbound metadata all fail before one image byte is
        requested.

        ```
        tarwin-package-pack mirrorselect \
          --host <host> [--port <port>] [--root <path>] \
          --architecture <aarch64|x64|rv64> [--security-floor <version>]
        tarwin-package-pack mirrorfetchselected \
          --host <host> [--port <port>] [--root <path>] \
          --architecture <aarch64|x64|rv64> --output <archive> [--evidence <validation.tvv>] \
          (--release-root <root certificate DER> | --platform-root <der>)...
          --boot-driver <archive member path>...
          [--trust certified|standard] [--revocations <revocation member>]
          [--now <unix seconds>] [--security-floor <version>]
        tarwin-package-pack mirrorfetchselectedcheck --package <archive> \
          --host <host> [--port <port>] [--root <path>] \
          --architecture <aarch64|x64|rv64> [--evidence <validation.tvv>] \
          (--release-root <root certificate DER> | --platform-root <der>)...
          --boot-driver <archive member path>...
          [--trust certified|standard] [--revocations <revocation member>]
          [--now <unix seconds>] [--security-floor <version>]
        ```

        `mirrorfetchselected` performs those small discovery fetches once and then
        reconstructs the selected train exactly as `mirrorfetch` does. Discovery
        selection never becomes installation trust; the signed train objects still
        authenticate under the caller's installation policy before output appears.
        Its validation evidence is operation `served-mirror-selected-fetch`: unlike
        explicit-prefix fetch evidence, the outcome also binds the catalog population
        count and bytes, the exact selected catalog entry and the selected TRM1
        document, so `evidencecheck` can rerun catalog selection itself and fail if a
        mirror now selects a different release for the architecture and security
        floor retained in evidence. `mirrorfetchselectedcheck` is the operator-facing
        return path: it resolves the current catalog selection again, reconstructs
        the selected train into private temporary storage under the same installation
        policy and byte-compares that canonical reproduction with the retained
        archive without mutating it. A valid archive of another release, a tampered
        mirror object or a catalog that now selects a different train all fail
        closed.
        """#)

        DocText("Local mirror staging").docHeading(1).tocID("local-mirror-staging")

        DocMarkdown(#"""
        Before a mirror can serve a train, release automation has to produce the
        object payload tree it uploads at `<prefix>objects/`. Plain archive extraction
        is not that contract: it proves object digests but does not authenticate the
        train under installation trust. `mirrorstage` closes that pre-upload gap. It
        verifies and extracts the
        package only under a temporary sibling, authenticates the extraction end to
        end and cross-checks the archive header, then moves the exact tree into place
        atomically. An unauthenticated or incomplete train never appears at the
        operator-visible mirror root.

        ```
        tarwin-package-pack mirrorstage --package <archive> --output <mirror-root> \
          (--release-root <root certificate DER> | --platform-root <der>)...
          --boot-driver <archive member path>...
          [--trust certified|standard] [--revocations <revocation member>]
          [--now <unix seconds>] [--security-floor <version>]
        tarwin-package-pack mirrorlayoutcheck --package <archive> --mirror <mirror-root> \
          [--evidence <validation.tvv>] \
          (--release-root <root certificate DER> | --platform-root <der>)...
          --boot-driver <archive member path>...
          [--trust certified|standard] [--revocations <revocation member>]
          [--now <unix seconds>] [--security-floor <version>]
        ```

        The output root must not exist: staging never merges into a tree that may
        carry stale objects. `mirrorlayoutcheck` authenticates the package again,
        then requires exactly the authenticated publication namespace and compares
        every object byte for byte in streaming passes. Extraction hashes one
        canonical object-tree transcript in the same pass that writes the
        authenticated objects - every path and declared size framed before its bytes
        in canonical archive order - and exact comparison carries that digest to the
        mirror tree, so validation evidence can bind the upload payload itself rather
        than merely the package container. Missing, truncated, overlong
        or changed objects fail, as do foreign files or directories, links and other
        non-regular entries. The tree is deliberately exact rather than tolerant of
        `.DS_Store` or `._*` spill: it is the machine contract for what will be
        uploaded, so host metadata must be excluded before upload rather than carried
        into the mirror namespace. The multi-megabyte staging and validation
        benchmark in `MirrorValidationTests` prints both operation durations, so
        release CI has an operation-level performance signal for the pre-upload gate.
        """#)

        DocText("Complete mirror release document trees").docHeading(1).tocID("complete-mirror-release-document-trees")

        DocMarkdown(#"""
        `mirrorstage` prepares only the object payload. The mirror document root a
        client discovers is the larger fixed namespace: `catalog.trc`, then for every
        release prefix the canonical `<prefix>train.trm` and the exact object tree at
        `<prefix>objects/`. `mirrorrelease` stages that complete tree from one or more
        authenticated train packages, and `mirrorreleasecheck` proves an operator-visible
        root is exactly what those same authenticated packages reproduce.

        ```
        tarwin-package-pack mirrorrelease --output <mirror-root> \
          --release-prefix <path> --package <archive> \
          [--release-prefix <path> --package <archive>]... \
          (--release-root <root certificate DER> | --platform-root <der>)... \
          --boot-driver <archive member path>... \
          [--trust certified|standard] [--revocations <revocation member>] \
          [--now <unix seconds>] [--security-floor <version>]
        tarwin-package-pack mirrorreleasecheck --mirror <mirror-root> \
          [--evidence <validation.tvv>] \
          --release-prefix <path> --package <archive> \
          [--release-prefix <path> --package <archive>]... \
          (--release-root <root certificate DER> | --platform-root <der>)... \
          --boot-driver <archive member path>... \
          [--trust certified|standard] [--revocations <revocation member>] \
          [--now <unix seconds>] [--security-floor <version>]
        ```

        Every package's archive is verified, extracted and authenticated under
        installation trust before the output root appears. Its canonical TRM1 bytes
        are derived from the same digest-bound extraction that is staged, and the
        catalog is derived from those exact metadata bytes; metadata is never copied
        from a separately supplied file that could describe different bytes. The
        output root must not exist and is moved into place only after every object,
        metadata record and the catalog are complete. Input source order does not
        change the resulting tree: release prefixes are processed in byte order and
        catalog entries use the TRC1 canonical order. One shared `--revocations`
        member remains the convenient policy for releases of one train across several
        architectures. A complete mirror may instead carry several train versions;
        then `--package-revocations <member>` immediately after a source's `--package`
        selects that train's member. A source-specific member overrides the shared
        member for that one source, while every omitted source uses the shared member
        or its train's empty member. Validation rejects any member whose embedded
        train is not the package's train, so revocation evidence can never cross a
        train boundary inside one mirror population.

        Extraction, authentication and metadata derivation of independent releases
        are independent work on disjoint bytes, so every multi-release operation -
        `mirrorrelease`, `mirrorreleasecheck` and `mirrorsitecheck` - evaluates them
        in parallel bounded to the host's processor count. Results collect in
        canonical prefix order and the first failure reported is exactly the one a
        sequential pass reports, so output bytes, error identity and reports are
        unchanged; only the wall time release automation waits on a mirror of many
        trains changes.

        `mirrorreleasecheck` authenticates every package again, compares each
        `<prefix>train.trm` byte for byte with freshly derived metadata, validates
        each `<prefix>objects/` tree exactly as `mirrorlayoutcheck` validates an
        object payload, requires the exact whole-root namespace and finally requires
        `catalog.trc` to reproduce byte for byte. Foreign files or directories,
        `.DS_Store` or `._*` spill, links, missing objects, changed bytes, nested
        release prefixes and a substituted catalog all fail closed. The tree is a
        machine upload contract, so host metadata is excluded rather than tolerated.
        The validation report also carries the complete-tree byte count and canonical
        transcript digest evidence uses: object digests are the digests extraction
        authenticated and exact validation carried, while metadata and catalog digests
        are computed from their canonical bytes. With `--evidence`,
        `mirrorreleasecheck` retains a TVV format-version-3 population record whose
        subject is that complete tree rather than only one train archive. Its
        catalog-ordered policy digest frames each train's effective revocation member,
        including source-specific overrides, in exactly the population order validation
        used.
        The benchmark in `MirrorReleaseTests` prints staging and validation durations
        for a multi-megabyte mirror tree, and `TrainValidationEvidenceTests` prints
        maximum-population evidence construction duration, giving release CI
        operation-level performance signals for the complete pre-upload layout and
        audit-evidence gates.
        """#)

        DocText("Served-mirror validation").docHeading(1).tocID("served-mirror-validation")

        DocMarkdown(#"""
        Neither the archive nor the release layout is what a device downloads: the
        mirror is. `tarwin-package-pack mirrorcheck` closes the distribution loop -
        it authenticates the package end to end under installation trust, then
        fetches every object of every edition from the mirror exactly as a device
        fetches it, over the same HTTP/1.1 range transport the update service
        composes (`HttpTrainSource`), and compares every delivered byte against the
        authenticated extraction.

        ```
        tarwin-package-pack mirrorcheck --package <archive> \
          --host <host> [--port <port>] --prefix <path> [--evidence <validation.tvv>] \
          (--release-root <root certificate DER> | --platform-root <der>)...
          --boot-driver <archive member path>...
          [--trust certified|standard] [--revocations <revocation member>]
          [--now <unix seconds>] [--security-floor <version>]
        ```

        `prefix` is the path the train's objects are published under, starting and
        ending with `/`, exactly as a device is configured with it; the port
        defaults to 80. The fetch covers the boot-set pair and the manifest,
        signature and image of the whole-image edition and of every delta edition
        under its `FROM-<base root>/` directory, for both slots. A conforming range
        response, the whole-object fallback, object-end answers and connection reuse
        behave exactly as they do on the device because the transport is the
        device's own implementation. Independent objects are independent byte
        streams, so validation transfers them in parallel bounded to the host's
        processor count; workers claim the canonical object sequence dynamically,
        each keeping one device-transport connection open across the same-slot
        objects it claims, writing no shared state, and collecting results in the
        same canonical object order a sequential pass uses. Once an object failure
        is known, no later unstarted object is claimed because it cannot change that
        first failure; transfers already in flight finish normally. Parallelism
        therefore changes wall time, never the compared bytes, report shape or first
        failure identity. A mirror object that ends early, carries one byte past the
        authenticated end or serves one differing byte fails the check, as do coded
        responses and unreachable or stalled servers; release automation treats the
        upload as published only after this passes. Integrity never comes from the
        channel: even over a flawless connection the bytes are the authenticated
        publication's or they are rejected. The report carries the
        extraction-established canonical object-tree digest across that comparison,
        so `--evidence` binds the exact served payload without another large-object
        pass solely for audit output. `MirrorValidationTests` also prints the
        duration of maximum-edition served-object validation, so release CI has an
        operation-level scale signal for the complete 52-delta publication window.
        """#)

        DocText("Served-mirror discovery validation").docHeading(1).tocID("served-mirror-discovery-validation")

        DocMarkdown(#"""
        `mirrorcheck` proves the object payload, but a device never starts from the
        objects: it discovers the train through `catalog.trc` at the mirror document
        root and the canonical metadata at `<prefix>train.trm` before selecting
        anything. `mirrordiscoverycheck` closes that half of the distribution loop.

        ```
        tarwin-package-pack mirrordiscoverycheck --package <archive> \
          --host <host> [--port <port>] [--root <path>] --release-prefix <path> \
          [--evidence <validation.tvv>] \
          (--release-root <root certificate DER> | --platform-root <der>)...
          --boot-driver <archive member path>...
          [--trust certified|standard] [--revocations <revocation member>]
          [--now <unix seconds>] [--security-floor <version>]
        ```

        `root` is the mirror document root's URL path, starting and ending with `/`;
        it defaults to `/`, the server root. `release-prefix` is the catalog layout
        prefix exactly as it appears in the catalog. The package authenticates end
        to end under installation trust first; discovery validation can never
        describe bytes the artifact did not authenticate. The canonical TRM1
        metadata is derived from the authenticated extraction, then both documents
        are fetched as whole documents over the same plain HTTP/1.1 transport: the
        served `train.trm` must reproduce the canonical bytes exactly, and the
        served `catalog.trc` must decode as a canonical TRC1 record carrying an
        entry for this release prefix whose train, security version, kernel
        architecture, system root, package size and digest match the authenticated
        train and whose metadata size and SHA-256 bind the exact metadata bytes the
        mirror served. A tampered, truncated, overlong, coded or missing document,
        ambiguous framing such as a duplicate or non-decimal content-length field, a catalog without
        an entry for the prefix, an entry whose train facts diverge and an entry
        that does not bind the served metadata all fail closed.
        Discovery documents are small bounded records - a catalog caps at 1024
        fixed-size entries - so each fetch is one bounded pass with a hard size
        ceiling a hostile mirror cannot stream past.
        """#)

        DocText("Complete served-mirror validation").docHeading(1).tocID("complete-served-mirror-validation")

        DocMarkdown(#"""
        `mirrorcheck` and `mirrordiscoverycheck` validate one release at a time, but
        a mirror is one channel whose catalog is canonical across every train and
        architecture it offers. `mirrorsitecheck` is the complete post-upload gate:
        it takes every release prefix/package pair the operator published, validates
        the served catalog, every metadata document and every object payload as one
        site.

        ```
        tarwin-package-pack mirrorsitecheck \
          --host <host> [--port <port>] [--root <path>] \
          --release-prefix <path> --package <archive> \
          [--release-prefix <path> --package <archive>]... [--evidence <validation.tvv>] \
          (--release-root <root certificate DER> | --platform-root <der>)... \
          --boot-driver <archive member path>... \
          [--trust certified|standard] [--revocations <revocation member>] \
          [--now <unix seconds>] [--security-floor <version>]
        ```

        Every package authenticates end to end under installation trust before one
        served byte is accepted. Canonical TRM1 metadata is derived from each
        authenticated extraction, the canonical TRC1 catalog is derived from those
        exact metadata bytes, and the served `catalog.trc` must reproduce that
        catalog byte for byte. A foreign entry for a release the operator did not
        publish, a missing entry, a substitution, a canonical-order violation or a
        stale train fact is therefore a site validation failure rather than an
        uninspected unrelated release. Each served `<prefix>train.trm` must then
        reproduce its canonical bytes exactly. Only after the complete discovery
        surface passes are the large object payloads fetched from
        `<root>/<prefix>objects/` through the device's own HTTP/1.1 range transport
        and compared byte for byte with the authenticated extractions. Those objects
        form one flattened canonical sequence across every release, transferred by one
        bounded worker pool rather than one pool per release serially; a short release
        therefore cannot leave processors idle behind a long release's tail. Workers
        claim objects dynamically from that shared sequence rather than receiving fixed
        partitions, so one large object cannot leave the other workers idle; they still
        reuse connections inside the same-slot, same-prefix runs they claim, and
        canonical byte comparison order plus first failure identity are unchanged.
        Once a failure is stored, workers do not claim later objects that cannot
        supersede it, although transfers already in flight finish.

        `root` is the document tree's URL path, starting and ending with `/` and
        defaulting to `/`; release prefixes remain the catalog layout prefixes inside
        that tree. Input source order is irrelevant: release reports are in prefix
        byte order and the catalog is the canonical TRC1 order. The command fails
        closed on duplicate or overlapping source prefixes, a tampered metadata
        document, a missing object, one changed object byte, transport coding and
        framing violations. Validation keeps each extraction private and removes it
        on every path; the discovery proof completes before any image object is
        fetched, so a broken catalog never costs an image transfer. The report
        carries each payload tree digest and reconstructs the complete
        catalog/metadata/object tree digest without rereading object payloads, so
        `--evidence` emits TVV format-version-3 population evidence for the served
        site.
        """#)

        DocText("Train package reconstruction from a served mirror").docHeading(1).tocID("train-package-reconstruction-from-a-served-mirror")

        DocMarkdown(#"""
        Every downstream artifact contract of this package - carried media, bootable
        recovery images, release layouts and the macOS transports - begins from the
        authenticated train package archive, but the archive itself is not an object
        the mirror serves: a mirror publishes the object payload tree and the
        discovery documents. `mirrorfetch` closes that reproduction loop without
        changing the mirror namespace. Because TPK1 packing is canonical, the archive
        is exactly reproducible from the object tree the mirror already serves, and
        the served TRM1 metadata binds the archive's size and whole-object SHA-256.

        ```
        tarwin-package-pack mirrorfetch \
          --host <host> [--port <port>] [--root <path>] --release-prefix <path> --output <archive> \
          [--evidence <validation.tvv>] \
          (--release-root <root certificate DER> | --platform-root <der>)...
          --boot-driver <archive member path>...
          [--trust certified|standard] [--revocations <revocation member>]
          [--now <unix seconds>] [--security-floor <version>]
        tarwin-package-pack mirrorfetchcheck --package <archive> \
          --host <host> [--port <port>] [--root <path>] --release-prefix <path> \
          [--evidence <validation.tvv>] \
          (--release-root <root certificate DER> | --platform-root <der>)...
          --boot-driver <archive member path>...
          [--trust certified|standard] [--revocations <revocation member>]
          [--now <unix seconds>] [--security-floor <version>]
        ```

        `root` is the mirror document root's URL path, starting and ending with `/`;
        it defaults to `/`, the server root. `release-prefix` is the catalog layout
        prefix the release is published under inside that root, also starting and
        ending with `/`. The metadata document is fetched whole from the release
        prefix below the document root at `train.trm`, and the canonical catalog at
        the document root must carry an entry for that exact prefix whose train facts
        match the metadata and whose size and SHA-256 bind the metadata bytes. A
        broken discovery chain therefore fails before an image transfer. Only then is
        every object of both slots and every edition the metadata names fetched
        through the device's own HTTP/1.1 range transport from the release prefix's
        `objects/` tree, exactly as a device fetches it. Fetching is bounded before
        authentication rather than merely after it: a manifest cannot exceed the
        fixed manifest record size, a signature cannot exceed the device transport's
        signature capacity, each image cannot exceed the exact size its TRM1 edition
        record publishes, and a boot set cannot exceed the bound package byte count.
        A mirror streaming beyond those limits fails closed at the first excess byte,
        so reconstruction cannot be turned into an unbounded staging write. Object
        transfers are independent and their destination files are disjoint, so they
        run in parallel bounded to the host's processor count after the edition
        directories have been staged. Workers claim the canonical object sequence
        dynamically rather than receiving fixed partitions, while each worker reuses
        one device-transport connection across the same-slot objects it claims;
        fetched byte counts and the first transfer failure remain those of the
        canonical sequential object order. A stored failure closes the shared queue
        to later unstarted objects, which cannot supersede it, while transfers
        already in flight finish.
        The assembled publication authenticates under installation trust exactly as
        `tarwin-package-check` validates a served directory before one output byte is
        written; a mirror serving bytes that are no authentic train fails there. The
        canonical archive is then reproduced from the authenticated tree and must be
        exactly the package the served metadata binds by size and SHA-256: a mirror
        whose objects authenticate as one train but whose metadata describes another,
        or whose objects do not reconstruct the bound package, never produces output.
        Archives published before shared object extents reproduce in canonical format
        version 1, because both spellings remain implementable; everything newer
        reproduces in format version 2. The output must not already exist and is
        published atomically by the pack contract; a failed reconstruction leaves no
        output behind. `MirrorFetchTests` prints maximum-edition reconstruction
        duration, covering the complete 52-delta publication window and giving
        release CI an operation-level scale signal for mirror-side artifact recovery.

        `mirrorfetchcheck` is the return-path validation half of that contract. It
        performs the same discovery-bound fetch, installation-trust authentication
        and canonical archive reproduction into private temporary storage, then
        byte-compares that reproduction with the retained archive passed as
        `--package`. The retained archive is never replaced or written beside: a
        missing, linked, truncated or mutated package, a valid package of another
        train, a tampered mirror object or a discovery chain that no longer binds the
        same reconstruction all fail closed. Success means the local artifact and the
        mirror's current object tree are exactly one canonical TPK1 package, not
        merely two files with the same name. Because validation has just established
        the reproduced package's size, whole-object digest, format spelling,
        authenticated train and metadata outcome, `--evidence` can retain them as a
        lineage-bound TVV record without reopening the artifact for an unbound
        digest pass. `MirrorFetchTests` also prints maximum-edition fetch-check
        duration, so the complete 52-delta return path has the same scale evidence
        as initial reconstruction.

        Installation trust comes from the signed manifests inside the fetched
        objects, never from the channel or the metadata. The reconstruction is
        exactly what the mirror serves: metadata is discovery evidence, so a mirror
        that consistently drops a delta edition from both its metadata and its object
        tree reproduces the smaller publication it describes. Release automation
        holding the original artifact digest detects that substitution by comparing
        it against the reproduced digest the report carries; `mirrorfetchcheck`
        performs that comparison as a complete validation rather than as a digest-only
        shortcut.
        """#)

        DocText("Offline validation evidence").docHeading(1).tocID("offline-validation-evidence")

        DocMarkdown(#"""
        The validation commands can retain their successful result as one canonical
        TVV validation-evidence record by passing `--evidence <path>` to
        `tarwin-package-check` for an exact publication tree, or to `validate`,
        `releasecheck`, `macosarchivecheck`, `macosimagecheck`,
        `releasebundlecheck`, `bootimagecheck`, `bootdiskcheck`,
        `mirrorlayoutcheck`, `mirrorreleasecheck`, `mirrorcheck`,
        `mirrordiscoverycheck`, `mirrorsitecheck`, `mirrorfetch`, `mirrorfetchcheck`,
        `mirrorfetchselected`, `mirrorfetchselectedcheck`, `mediacheck` or
        `bootmediacheck`. New validation emits TVV format version 3, a fixed-width
        digest-trailered record binding the operation, train, kernel architecture,
        security facts, certificate-validation instant, anti-rollback floor,
        root/driver/revocation population, target root, kernel digest, validation
        subject and canonical digests over the complete
        semantic report and exact ordered installation-policy inputs. It also carries
        an exact train-publication lineage digest binding the authenticated semantic
        train facts to the object-tree evidence validation established. Operations
        whose input boundary is one TPK1 package also carry that exact package object
        (size plus whole-object SHA-256 including the digest trailer) in the extension
        fields; catalog-population operations use the same fields for their train
        population instead. Operations that authenticate a recovery boot set carry a
        second exact lineage digest over the boot-set facts plus the
        archive/signature byte pair authentication consumed. TVV is audit and
        reproduction evidence, not installation trust and
        not a signature. Format versions 1 and 2 predate those lineage bindings; they
        remain decodable so historical retained evidence can be reproduced byte for
        byte after revalidation, but they do not satisfy exact release evidence gates
        and new validation does not emit them.

        For a single artifact the validation subject is that artifact's whole byte
        object. Exact publication validation is different: its subject is a canonical
        framed path/size/object-digest transcript established while the validator
        authenticated boot objects and manifests and compared each image pair, with
        the byte count covering every publication object. Train-package evidence
        uses the size and digest the archive validation pass itself proved rather
        than reopening the mutable artifact path afterward.
        The macOS transports have the same binding: ZIP64 validation hashes the exact
        local-record, object, central-directory and end-record byte sequence it
        structurally checks and extracts, and UDIF validation hashes the ordered
        media, XML and trailer bytes whose checksums and structure it checks. Their
        evidence constructors therefore consume validation reports carrying the
        artifact digest; no evidence path reopens a mutable transport after
        validation. Recovery volume and disk images have the same whole-artifact
        binding: their validators reproduce the deterministic image authenticated
        inputs imply, hash the presented artifact during the exact comparison pass
        and return those facts in their validation reports. Served mirror-fetch
        evidence uses the complete TPK1 object's size and whole-object SHA-256
        (including its digest trailer) that the exact retained-archive comparison
        proved; TRM1's pre-trailer metadata identity remains bound in the outcome
        rather than becoming the artifact subject. That outcome digest also binds
        the canonical metadata, authenticated publication, transfer population and
        TPK1 format spelling. Carried and bootable recovery-media
        validators instead hash a canonical framed path, size and byte
        transcript during the same streaming comparison that proves every media byte
        equal to its authenticated input; ignored macOS metadata never enters the
        transcript. For a release layout the subject is the canonical TRL1 inventory
        whose object digests bind the tree, and for a release bundle it is the
        canonical TRB1 family inventory. A local mirror object payload has no
        inventory object, so its subject is the canonical extracted-tree digest whose
        framed path/size/byte transcript extraction established and byte-for-byte
        validation carried to the mirror tree; the subject byte count is the aggregate
        compared object bytes. Served payload evidence uses the same extracted-tree
        digest a `mirrorcheck` comparison carries, and served discovery evidence
        uses a digest of the exact served
        catalog-byte-count/catalog/metadata-byte-count/metadata transcript. A
        complete local or served mirror is a population rather than one train:
        `mirrorreleasecheck` and `mirrorsitecheck` therefore use the population
        extension of TVV format version 3. Their first semantic fields describe the
        first catalog train, while the record also binds a canonical train-population
        count and digest (release prefix, train, architecture, security version,
        target root and kernel digest in catalog order), an aggregate
        effective-revocation byte count and a canonical digest of the complete
        document tree. That tree transcript is made from the catalog, metadata and
        object digests validation already authenticated or compared, so no
        artifact-sized object is read a second time solely to write evidence; served
        mirror-site validation reconstructs the same boundary from the exact served
        catalog and metadata bytes plus extraction-established object digests. This
        keeps evidence small while still tying it to the artifact boundary
        validation actually checked. Evidence input is bounded before allocation to
        one byte past the largest canonical TVV record. Evidence output uses the same
        atomic no-overwrite durability contract as every other packaging artifact.

        `tarwin-package-pack evidencecheck --evidence <tvv>` takes the artifact input
        matching the operation stored in the record (`--publication` for exact
        publication-tree evidence, `--package`, `--release`,
        `--release-archive`, `--release-disk-image`, `--release-bundle`, or `--image`
        with the recovery image's `--package`, `--recovery-boot-set` and
        `--recovery-signature` inputs, `--package` with `--mirror` for mirror-layout
        evidence, or `--mirror` with the complete mirror release's repeated
        `--release-prefix`/`--package` source pairs for mirror-release evidence,
        `--package` with `--host`/`--prefix` for served payload evidence, `--package`
        with `--host`/`--discovery-prefix` for served discovery or explicit-prefix
        mirror-fetch evidence, `--package` with `--host` and no prefix input for
        catalog-selected mirror-fetch evidence, `--host`
        with repeated `--release-prefix`/`--package` source pairs for served
        mirror-site evidence, or `--package` with `--media` and, for bootable
        media, `--recovery-boot-set` and `--recovery-signature`) and the same
        explicit trust options as validation. It decodes the retained evidence,
        runs the complete validation again, reconstructs the evidence and requires
        bit-for-bit structural equality. The validation instant and security floor
        recorded in the evidence are reused unless the operator explicitly overrides
        them; roots, trust class, revocation bytes and boot drivers remain explicit
        operator inputs. A stale artifact, changed trust policy, deliberately wrong
        validation instant or floor, or evidence from a different operation therefore
        fails closed instead of being accepted as an audit trail. When the retained
        record is legacy version 1 or 2, the command deliberately reconstructs that
        legacy shape after performing the same complete validation so old audit
        objects remain exactly reproducible; a version-3 record keeps and checks its
        publication and recovery lineage bindings. Because mirror-fetch evidence
        predating version 3 used TRM1's pre-trailer metadata identity as its subject,
        legacy reproduction deliberately keeps that historical subject spelling even
        though the complete modern validation still establishes the whole-object
        digest internally.
        """#)

        DocText("Validation evidence sets").docHeading(1).tocID("validation-evidence-sets")

        DocMarkdown(#"""
        A release gate rarely produces one validation record in isolation: package,
        layout, transport, recovery-image, mirror and post-upload evidence form one
        audit boundary for the release. TVE1 is the self-contained canonical artifact
        carrying that population. `evidenceset` decodes every supplied TVV record,
        orders the canonical records strictly by their bytes, embeds them complete in
        one digest-trailered artifact and publishes it through the same atomic
        no-overwrite durability contract as every other output. Input filenames,
        input order and host paths do not enter the artifact. An empty population,
        more than 4096 records or an exact duplicate is refused; a duplicate usually
        means one gate was supplied twice while another was omitted.

        ```
        tarwin-package-pack evidencecheck --evidence <validation.tvv> \
          (<artifact inputs matching the recorded operation>) \
          (--release-root <root certificate DER> | --platform-root <der>)...
          --boot-driver <archive member path>...
          [--trust certified|standard] [--revocations <revocation member>]
          [--now <unix seconds>] [--security-floor <version>]
        tarwin-package-pack evidenceset --output <validation.tve> \
          --evidence-input <validation.tvv> [--evidence-input <validation.tvv>]...
        tarwin-package-pack evidencesetverify --evidence-set <validation.tve>
        tarwin-package-pack evidencesetcheck --evidence-set <validation.tve> \
          --evidence-input <validation.tvv> [--evidence-input <validation.tvv>]...
        tarwin-package-pack evidencesetgate --evidence-set <validation.tve> \
          --require <operation> [--require <operation>]...
        tarwin-package-pack evidencesetmirrorgate --evidence-set <validation.tve>
        ```

        `evidencesetverify` structurally decodes one artifact and prints the records
        it binds. `evidencesetcheck` decodes the set and the complete input population
        and requires the canonical set to reproduce exactly. Every embedded TVV record
        is itself decoded and required to be canonical, entry order and boundaries are
        strict, trailing bytes are impossible and the outer SHA-256 trailer binds the
        whole artifact. The artifact is bounded before allocation to its fixed maximum
        size. TVE1 is audit and reproduction evidence, never installation trust or a
        signature: it proves exactly which successful validation records were retained
        together, while `evidencecheck` remains the operation that reruns those
        validations against their artifacts and policy.

        Structural retention alone does not say whether the retained population is
        the one a release channel requires. `evidencesetgate` evaluates the immutable
        set against the exact operations supplied with `--require`; spellings are
        stable machine tokens such as `train-publication`, `train-package`,
        `release-layout`, `macos-archive`, `release-bundle` and
        `served-mirror-site`. Every required operation must occur exactly once, no
        other operation may occur, distinct
        records for one operation are ambiguous rather than redundant, and evidence
        covering more than one train cannot be flattened into a single-train gate.
        When mirror records cover exactly one train, their release-prefix population
        bindings must still be identical: equal printable first-train facts alone
        could otherwise mix different catalog namespaces. The train, kernel
        architecture, target root, kernel digest, security facts,
        validation instant, trust class, exact train-publication lineage and canonical
        installation-policy digest must agree across the population. Every operation
        whose validation consumes one TPK1 package must carry one identical exact
        package-object binding, so byte-identical extracted publications in different
        canonical TPK1 format-version-1 and version-2 containers do not collapse into
        one release gate. Every operation that authenticates recovery media must also
        carry one identical exact recovery archive/signature lineage. Records in
        legacy TVV versions cannot satisfy the
        gate because those versions predate lineage binding. A pipeline using this
        gate passes one explicit `--now` to every validation it intends to combine;
        independent wall-clock instants are different policies even when every
        validation succeeds. The gate emits a typed refusal or one coherent report;
        it adds semantics to TVE1 without another audit artifact format.

        Mirror publication has a second exact evidence shape because its subject is a
        catalog population rather than one train. `evidencesetmirrorgate` requires
        exactly one `mirror-release` record and one `served-mirror-site` record, with
        no additional operation. Both must carry population evidence, their
        population counts and canonical train-population digests must be identical,
        their exact first-publication lineage digests and complete document-tree
        subjects must be identical, and their first-train facts and
        installation-policy digests must agree. The pre-upload complete mirror tree
        and post-upload served mirror are therefore evidence of one catalog state;
        independently valid evidence for two
        different generations, architectures or release-prefix populations fails
        closed. Multi-train catalogs are valid here because the population digest,
        not the first train's printable fields, is the semantic binding.
        """#)

        DocText("Output durability").docHeading(1).tocID("output-durability")

        DocMarkdown(#"""
        Every operator-visible output of this package, whether a single artifact or a
        staged directory tree, is written below a private temporary sibling and moved
        into place only after its complete bytes are synchronized. Directory trees are
        walked once at that boundary, children before parents, so the objects inside
        the tree and the directory entries that name them reach the host platform's
        durability barrier before the root rename. After the rename the output
        directory chain is synchronized upward; macOS uses its full power-cut barrier
        where the volume provides one. A failure of any barrier fails the operation:
        release automation never receives success for output whose namespace or bytes
        were not ordered. The tree pass is bounded by the publication format's object
        count and the directory pass by path depth, so durability adds release-time
        work proportional to the objects being published rather than to mirror or
        release history.

        Existing outputs are never replaced. The early existence check rejects the
        common conflict, including a dangling symbolic link, and the publication rename
        itself uses the host's atomic no-replace namespace operation on macOS, Linux
        and Windows rather than trusting that check after concurrent output can race
        it. An output conflict is part of the contract rather than a convenience
        overwrite, because release automation must not lose the only copy of a
        previously authenticated artifact or mistake a stale artifact for the one just
        produced. Private staging directories are removed on failure; an
        operator-visible output appears only after authentication and production
        complete.
        """#)

        DocText("Library").docHeading(1).tocID("library")

        DocMarkdown(#"""
        `TarwinPackaging` exposes `validateTrainPublication` for release CI and the
        `TrainPublicationValidationError` cases a caller can present, with the report
        carrying the kernel architecture established by boot-set artifact validation
        and the canonical publication object-tree evidence established by the same
        validating pass,
        plus `validateTrainPackage` for the end-to-end artifact gate,
        `validateTrainPackageArtifact` for the same gate together with the verified
        package size and whole-object digest evidence needs, and the macOS transport
        validation report types carrying their complete artifact digests from the
        passes that validated them,
        `stageTrainMirrorLayout` and `validateTrainMirrorLayout` for the exact
        pre-upload mirror document tree,
        `validateTrainMirror` and the host-side `TrainMirrorConnection` for the
        served-mirror distribution gate,
        `validateTrainMirrorDiscovery` for the served discovery-document chain of
        `catalog.trc` and per-release metadata,
        `validateTrainMirrorSite` for the complete served mirror channel across every
        release prefix, metadata document and object payload,
        `fetchTrainMirrorPackage` for reconstructing the canonical train package
        archive from a served mirror under installation trust and
        `validateTrainMirrorPackageFetch` for validating a retained archive byte for
        byte against the mirror's current canonical reconstruction,
        `selectTrainRelease` and `resolveTrainMirrorRelease` for exact catalog-driven
        release discovery, `fetchSelectedTrainMirrorPackage` for reconstruction of
        the catalog-selected train and `validateSelectedTrainMirrorPackageFetch` for
        proving a retained archive byte for byte against the current selected release,
        `stageTrainMirrorRelease` and `validateTrainMirrorRelease` for the complete
        mirror document tree carrying `catalog.trc`, per-release metadata and object
        payloads,
        `stageTrainRecoveryMedia` and `validateTrainRecoveryMedia` for the
        carried-media layout, `stageBootableRecoveryMedia` and
        `validateBootableRecoveryMedia` for authenticated bootable recovery media,
        `stageBootableRecoveryVolumeImage` and `validateBootableRecoveryVolumeImage`
        for the reproducible raw FAT recovery artifact, plus
        `validateBootableRecoveryVolumeImageArtifact` for the same gate with the
        image size and digest established by exact validation,
        `stageBootableRecoveryDiskImage` and `validateBootableRecoveryDiskImage`
        for the GPT-partitioned physical recovery artifact, plus
        `validateBootableRecoveryDiskImageArtifact` for its evidence-carrying artifact
        report,
        `stageTrainReleaseLayout` and `validateTrainReleaseLayout` for the complete
        self-contained release layout carrying both recovery image forms and its
        canonical inventory codec,
        `stageMacOSTrainReleaseArchive` and `validateMacOSTrainReleaseArchive` for
        the macOS-native ZIP64 transport of that layout, plus
        `materializeMacOSTrainReleaseArchive` for atomically returning that transport
        to its authenticated layout,
        `stageMacOSTrainReleaseDiskImage` and `validateMacOSTrainReleaseDiskImage`
        for the attachable read-only UDIF transport of that layout, plus
        `materializeMacOSTrainReleaseDiskImage` for the same authenticated
        materialization path,
        `stageTrainReleaseBundle` and `validateTrainReleaseBundle` for the atomic
        layout/ZIP64/UDIF release family and its mixed-artifact validation, plus the
        `encodeTrainReleaseBundleInventory`/`decodeTrainReleaseBundleInventory` codec
        for its canonical TRB1 family inventory,
        the `make*ValidationEvidence` constructors for offline package, layout,
        transport, bundle, recovery-image, exact publication-tree, exact mirror-payload, served-mirror
        package-fetch and complete mirror-release population evidence,
        `emitTrainValidationEvidence`,
        `verifyTrainValidationEvidence`, `checkTrainValidationEvidence` and the
        `encodeTrainValidationEvidence`/`decodeTrainValidationEvidence` codec for the
        canonical legacy and lineage-bound TVV audit record, plus
        `makeTrainValidationEvidenceSet`,
        `emitTrainValidationEvidenceSet`, `verifyTrainValidationEvidenceSet`,
        `checkTrainValidationEvidenceSet` and the
        `encodeTrainValidationEvidenceSet`/`decodeTrainValidationEvidenceSet` codec
        for the self-contained canonical TVE1 validation-evidence population,
        `validateTrainValidationEvidenceGate` for exact single-train operation-population
        validation, `validateTrainMirrorValidationEvidenceGate` for exact local/served
        mirror-population validation and `trainValidationEvidenceOperationToken`/
        `parseTrainValidationEvidenceOperation` for the machine-token boundary,
        plus `packTrainPublication`, `verifyTrainPackage` and
        `extractTrainPackage` for the reproducible artifact,
        `emitTrainReleaseMetadata`, `verifyTrainReleaseMetadata`,
        `checkTrainReleaseMetadata` and the
        `encodeTrainReleaseMetadata`/`decodeTrainReleaseMetadata` codec for the
        release metadata record, `updatePath(release:running:)`,
        `planTrainReleaseDownload(release:holding:volumeReplaceable:)` and
        `planTrainReleaseUpdate(release:running:holding:)` for update discovery
        planning, and `makeTrainReleaseCatalog`,
        `emitTrainReleaseCatalog`, `verifyTrainReleaseCatalog`,
        `checkTrainReleaseCatalog` and the
        `encodeTrainReleaseCatalog`/`decodeTrainReleaseCatalog` codec for mirror
        release discovery. The packaging
        rules are implemented in the package rather than shell so the same validation
        runs on macOS, Linux and Windows-hosted release tooling.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
