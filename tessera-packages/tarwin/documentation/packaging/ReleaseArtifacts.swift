import DocKit

/// Complete release layouts, macOS transport archives and disk images, and
/// release-family bundles.
///
/// Converted from the release-artifact sections of
/// `tessera-packages/tarwin/packaging/README.md`. The markdown original
/// remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "Tarwin release artifacts", path: "tarwin/packaging/release-artifacts")
enum ReleaseArtifactsGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A train package and recovery boot set are not yet the release operator's artifact family. Tarwin packaging first stages a complete self-contained release layout, then derives macOS-native transport forms from the authenticated layout and finally binds layout and transports as one family. Every transformation preserves installation trust by validating the signed train and recovery boot set in the layout itself; transport checksums and inventories are evidence of transport integrity and family membership, never a substitute for that trust.
        """#)

        DocText("Complete release layouts").docHeading(1).tocID("release-layouts")

        DocText(#"""
        `release` turns one authenticated train package and one authenticated recovery boot-set pair into the self-contained directory release automation ships. The layout carries `train.tpk`, the canonical TPK1 package archive; `train.trm`, the canonical TRM1 release metadata reproduced from it; `recovery.img`, the deterministic bootable FAT recovery volume image; `recovery-disk.img`, the deterministic GPT-partitioned physical recovery disk image carrying that same volume as its EFI System Partition; `recovery.tir` and `recovery.sig`, the exact authenticated recovery boot-set pair inside those images; and `release.trl`, a canonical TRL1 inventory binding the train and security version plus the size and whole-object SHA-256 of the six artifacts.
        """#)

        DocCode(#"""
        tarwin-package-pack release --package <archive> --output <release-directory> \
          --recovery-boot-set <archive> --recovery-signature <signature> \
          (--release-root <root certificate DER> | --platform-root <der>)... \
          --boot-driver <archive member path>... \
          [--trust certified|standard] [--revocations <revocation member>] \
          [--now <unix seconds>] [--security-floor <version>]
        tarwin-package-pack releasecheck --release <release-directory> [--evidence <validation.tvv>] \
          (--release-root <root certificate DER> | --platform-root <der>)... \
          --boot-driver <archive member path>... \
          [--trust certified|standard] [--revocations <revocation member>] \
          [--now <unix seconds>] [--security-floor <version>]
        """#, language: "sh")

        DocText(#"""
        The package artifact is repacked from the authenticated extraction rather than reopening the input path after validation; because each supported TPK1 format version is canonical those are the same bytes without a time-of-check/time-of-use gap. Packages newly packed by this tooling use format version 2. Release staging preserves whichever supported canonical version its input carries, and exact validation reproduces that same version so a historical format-version-1 release remains checkable rather than being rejected merely for predating shared extents.
        """#)

        DocText(#"""
        The recovery boot-set pair is copied from the bytes that authenticated, not reread from their input paths. All output is written below a temporary sibling and moved into place only after every artifact and the inventory are complete. A TRL1 inventory (format version 2) is small and canonical; its own trailing SHA-256 makes a tampered inventory self-evident, while its whole-object digests bind the larger artifacts before validation.
        """#)

        DocText(#"""
        `releasecheck` needs only the release directory plus installation trust: the recovery pair authenticates from the layout itself, the recovery volume and physical disk images are validated byte for byte against that authenticated pair and train, the package authenticates as an installable train, and every deterministic artifact must reproduce byte for byte from the authenticated extraction. A merely equivalent foreign FAT geometry, GPT layout, object order or archive spelling is not the release artifact.
        """#)

        DocText(#"""
        Foreign objects reject the layout, except `.DS_Store` and `._*` metadata names macOS itself adds when a directory is browsed or copied. The exact namespace is otherwise fixed, so release automation cannot accidentally ship a stale or unrelated file beside the train. Staging one input twice produces the same bytes for every artifact and the inventory on every host.
        """#)

        DocText(#"""
        Artifact production and checking are parallel where the contract is independent: package/metadata emission runs beside recovery-image generation, reproduction checking uses the same two lanes, and the six whole-object inventory hashes use the host's processors. Results are still collected in the serial contract's order, the first failure identity is unchanged, and parallelism never makes a partial output publishable; only the wall time of staging and `releasecheck` changes.
        """#)

        DocText("macOS transport archives").docHeading(1).tocID("macos-archives")

        DocText(#"""
        The release directory is the install contract, but macOS user-mode tools move directories poorly: Finder copies can add metadata files and ordinary file transfer does not preserve one artifact boundary. `macosarchive` turns an authenticated release layout into one canonical ZIP64 archive that Finder, Archive Utility and `ditto` unpack natively. The transport is uncompressed ZIP64: compression is not part of the install contract, and storing members keeps every transported byte exactly the authenticated artifact byte without depending on a host compression implementation.
        """#)

        DocCode(#"""
        tarwin-package-pack macosarchive --release <release-directory> --output <zip> \
          (--release-root <root certificate DER> | --platform-root <der>)... \
          --boot-driver <archive member path>... \
          [--trust certified|standard] [--revocations <revocation member>] \
          [--now <unix seconds>] [--security-floor <version>]
        tarwin-package-pack macosarchivecheck --release-archive <zip> [--evidence <validation.tvv>] \
          (--release-root <root certificate DER> | --platform-root <der>)... \
          --boot-driver <archive member path>... \
          [--trust certified|standard] [--revocations <revocation member>] \
          [--now <unix seconds>] [--security-floor <version>]
        """#, language: "sh")

        DocText(#"""
        Emission validates the complete release layout before writing. Each artifact is then streamed once into the archive while its SHA-256 is recomputed and checked against the authenticated inventory, so a file replaced after validation cannot ride through the copy. `release.trl` is encoded from that inventory rather than reread. Entries are exactly the six release artifacts followed by the inventory, in that order, at the archive root.
        """#)

        DocText(#"""
        There are no directory entries, comments, padding, permissions, extra fields beyond ZIP64 sizing, data descriptors, multiple disks or host timestamps: the fixed 1980-01-01 ZIP date is used and every member is a stored ZIP64 record. One input therefore produces one byte sequence on every host. Output is staged under a temporary sibling and moved into place only after the complete central directory and end records are synchronized.
        """#)

        DocText(#"""
        `macosarchivecheck` first requires that exact canonical ZIP64 spelling, including entry order, record placement and end records, then extracts into a private temporary directory while checking every member's CRC-32 and validates the extraction exactly as `releasecheck` validates a release layout. ZIP CRCs are transport integrity only; installation trust still comes from the signed train and recovery boot-set validation. Foreign or reordered entries, trailing bytes, a tampered member and noncanonical ZIP spelling all fail closed.
        """#)

        DocText("macOS release disk images").docHeading(1).tocID("macos-disk-images")

        DocText(#"""
        `macosimage` is the macOS-native attachable form of the same complete release layout. It emits one read-only uncompressed UDIF image. The UDIF media bytes are a deterministic MBR-partitioned disk whose single FAT16 or FAT32 volume carries exactly the six release artifacts followed by `release.trl` at the volume root, in canonical order. The volume is formatted by this package with epoch timestamps; no host disk-image, partition or formatting tool is part of production, so one authenticated release produces one byte sequence on every host.
        """#)

        DocCode(#"""
        tarwin-package-pack macosimage --release <release-directory> --output <release.dmg> \
          (--release-root <root certificate DER> | --platform-root <der>)... \
          --boot-driver <archive member path>... \
          [--trust certified|standard] [--revocations <revocation member>] \
          [--now <unix seconds>] [--security-floor <version>]
        tarwin-package-pack macosimagecheck --release-disk-image <release.dmg> [--evidence <validation.tvv>] \
          (--release-root <root certificate DER> | --platform-root <der>)... \
          --boot-driver <archive member path>... \
          [--trust certified|standard] [--revocations <revocation member>] \
          [--now <unix seconds>] [--security-floor <version>]
        """#, language: "sh")

        DocText(#"""
        The image uses one uncompressed UDIF block run over the whole MBR disk. Its CRC-32 data, block and master checksums make transport corruption detectable by macOS, but those checksums are not installation trust. Staging validates the release first and then re-checks every artifact digest in the same pass that copies it into the volume; `release.trl` is encoded from the validated inventory rather than reread. Output is written to a temporary sibling, synchronized and moved into place only when complete, never replacing an existing output.
        """#)

        DocText(#"""
        `macosimagecheck` fails closed on any noncanonical byte spelling: malformed or nonexact UDIF XML, trailer or checksums, nonzero pre-partition padding, foreign MBR partitions, malformed FAT structure, missing, duplicate or foreign root entries, or unexpected filesystem state. It extracts the exact root namespace into a private temporary directory and validates it exactly as `releasecheck` validates a release layout, requires that the release inventory imply the same deterministic FAT geometry, partition table and disk length, and then reproduces the deterministic UDIF artifact that authenticated layout implies. The presented image must equal that reproduction byte for byte. Finder metadata, foreign filesystem slack, allocation-order variation or any other write cannot therefore be accepted as a Tarwin release image. The comparison pass also establishes the whole-artifact size and digest validation evidence binds.
        """#)

        DocText("Materializing macOS transports").docHeading(1).tocID("materializing-transports")

        DocText(#"""
        The two macOS transports are convenient to move, but installation automation consumes the release layout. Unpacking either one with a general-purpose host tool would separate transport decoding from the installation-trust validation that gives the bytes meaning. `macosarchivematerialize` and `macosimagematerialize` close that return path: they decode the canonical transport into a private sibling of the caller's output, validate that exact tree end to end as a release layout, synchronize it and rename it into place only after authentication succeeds.
        """#)

        DocCode(#"""
        tarwin-package-pack macosarchivematerialize --release-archive <zip> --output <release-directory> \
          (--release-root <root certificate DER> | --platform-root <der>)... \
          --boot-driver <archive member path>... \
          [--trust certified|standard] [--revocations <revocation member>] \
          [--now <unix seconds>] [--security-floor <version>]
        tarwin-package-pack macosimagematerialize --release-disk-image <release.dmg> --output <release-directory> \
          (--release-root <root certificate DER> | --platform-root <der>)... \
          --boot-driver <archive member path>... \
          [--trust certified|standard] [--revocations <revocation member>] \
          [--now <unix seconds>] [--security-floor <version>]
        """#, language: "sh")

        DocText(#"""
        Archive materialization enforces the same canonical ZIP64 spelling and entry CRCs as `macosarchivecheck` while writing the private tree. Disk-image materialization enforces the same canonical UDIF, MBR, FAT, object-namespace, inventory-implied geometry and exact artifact-reproduction checks as `macosimagecheck`. In both cases the output path must not already exist; malformed, tampered or unauthentic input leaves no operator-visible release directory and removes its private staging tree. Because the result is the authenticated layout itself, it can be checked again with `releasecheck`, packed into either transport byte-for-byte by the canonical staging operations, or used directly by installation automation without trusting the transport channel or host unpacker.
        """#)

        DocText("Release bundles").docHeading(1).tocID("release-bundles")

        DocText(#"""
        Release CI ships the install layout and its two macOS transports as one family. Validating `release/`, `release.zip` and `release.dmg` separately proves that each artifact is authentic, but not that all three belong to the same train: a valid transport from an older or otherwise different release would pass its own check beside the wrong layout. `releasebundle` and `releasebundlecheck` close that release-assembly gap.
        """#)

        DocCode(#"""
        tarwin-package-pack releasebundle --package <archive> --output <bundle> \
          --recovery-boot-set <archive> --recovery-signature <signature> \
          (--release-root <root certificate DER> | --platform-root <der>)... \
          --boot-driver <archive member path>... \
          [--trust certified|standard] [--revocations <revocation member>] \
          [--now <unix seconds>] [--security-floor <version>]
        tarwin-package-pack releasebundlecheck --release-bundle <bundle> [--evidence <validation.tvv>] \
          (--release-root <root certificate DER> | --platform-root <der>)... \
          --boot-driver <archive member path>... \
          [--trust certified|standard] [--revocations <revocation member>] \
          [--now <unix seconds>] [--security-floor <version>]
        """#, language: "sh")

        DocText(#"""
        The bundle root carries exactly `release/` (the complete TRL1 release layout), `release.zip` (its canonical ZIP64 transport), `release.dmg` (its canonical UDIF transport) and `release.trb` (the canonical TRB1 family inventory). TRB1 is a fixed-width digest-trailered record naming the train, security version and target system root and carrying the size and whole-object SHA-256 of `release/release.trl`, `release.zip` and `release.dmg` in that fixed order. It gives release automation one small machine-readable boundary for the assembled family without parsing either macOS transport; its digests are transport evidence, never installation trust.
        """#)

        DocText(#"""
        Staging authenticates the package and recovery pair before the layout is written, then produces both transports from that same staged layout in parallel. Neither transport revalidates the just-staged layout from scratch during production; their object copies still recompute and enforce the authenticated inventory digests, so a replaced artifact cannot ride into either output. The three inventory object hashes are computed in parallel after transport production, `release.trb` is written as one synchronized small object, and the whole bundle is staged below a private sibling, synchronized and renamed only when all four outputs are complete.
        """#)

        DocText(#"""
        `releasebundlecheck` first validates `release/` exactly as `releasecheck`, then validates the archive and disk image end to end in parallel. The authenticated release report inside each transport must equal the layout's report exactly, including train, security version, recovery boot-set facts and the complete TRL1 inventory. A mixed family therefore fails closed even when every artifact is individually a valid Tarwin release.
        """#)

        DocText(#"""
        Validation then decodes the canonical TRB1 record, requires its train facts to be the authenticated layout's and compares every size and whole-object digest with a streaming pass over the object it names. A substituted, truncated or repointed inventory fails even when the artifacts themselves authenticate. Foreign, missing or wrongly typed bundle entries fail before validation; `.DS_Store` and `._*` names at the bundle root are ignored as macOS metadata because bundle consumers never interpret them. The transports remain transport forms rather than additional install artifacts: installation trust still comes only from the signed train and recovery boot set inside `release/`.
        """#)
    }
}
