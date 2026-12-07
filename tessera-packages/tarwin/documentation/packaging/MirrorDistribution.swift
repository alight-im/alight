import DocKit

/// Train metadata, catalogs, mirror document trees, served-mirror validation
/// and canonical package reconstruction.
///
/// Converted from the mirror and discovery sections of
/// `tessera-packages/tarwin/packaging/README.md`, including the document-root
/// mirror reconstruction contract. The markdown original remains canonical
/// until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "Tarwin mirror distribution", path: "tarwin/packaging/mirror-distribution")
enum MirrorDistributionGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A mirror is a distribution channel, not a trust root. Discovery records let a device select a train without downloading every artifact, and object payloads are fetched through the same HTTP/1.1 range transport the update service composes. Installation trust still comes only from the signed manifests, boot sets, images and recovery boot set validated under the caller's enrolled roots and policy.
        """#)

        DocText("Train release metadata").docHeading(1).tocID("train-release-metadata")

        DocText(#"""
        `tarwin-package-pack metadata` produces the small canonical object release automation publishes beside the archive: TRM1 format version 3. It names the train, its security version, target system root, kernel architecture, kernel and system call table digests, the package's own digest and size, the signed kernel/firmware/tarboot change facts and 52-train window needed for the section 29 update-path decision, and every image edition with its base root, size and digest. A mirror or device learns what an update decision needs without downloading the archive; in particular it never offers an update artifact for the wrong kernel architecture, and it can decide whether live activation is possible, whether soft reboot remains in the signed window or whether firmware or tarboot change requires full reboot. The first edition is always the whole image because it is the update fallback of section 29.1, and at most 52 nonzero delta editions follow it: the UP-071 signed-train-window bound. Publication validation enforces the same bound before edition objects are read, and metadata emission itself refuses either an overpopulated archive or a `FROM-<zero root>` delta spelling, so an invalid train cannot become metadata merely because it bypassed publication validation.
        """#)

        DocCode(#"""
        tarwin-package-pack metadata --package <archive> --output <metadata>
        tarwin-package-pack metacheck --package <archive> --metadata <metadata>
        """#, language: "sh")

        DocText(#"""
        Emission verifies the archive end to end first, then decodes the signed manifests of both slots and every edition the archive carries and cross-checks them against that slot's archived objects. Every object derivation consumes is re-proved against the exact size and digest the verified index gives it, so replacing a boot set or manifest after verification cannot carry facts the authenticated bytes never contained. A manifest whose claimed boot-set archive, detached signature, kernel member digest, image size or image digest is not what the archive carries never becomes metadata. Because TRM1 names one image digest for an edition, the slot manifests must describe one train and their image objects must bind to the same size and digest; a missing or divergent slot-B object is not one metadata emission can overlook. The kernel architecture and kernel digest are read from both boot-set kernel images and emission refuses the archive when they differ. Every edition must also carry the root train's signed update facts and train window, because the activation path must be a property of the train rather than whichever delta spelling a device happened to select.
        """#)

        DocText(#"""
        The record is reproducible: one archive produces one byte sequence on every host. Release automation checks reproduction with `metacheck`, which byte-compares a served pair. Emission never replaces an existing output and publishes the record by rename only after its complete bytes are synchronized. Metadata binds digests, update-path facts and the architecture only; authenticating the signatures against enrolled roots remains `tarwin-package-check`'s contract.
        """#)

        DocText(#"""
        Three small planning operations consume that evidence without turning it into trust. `updatePath(release:running:)` is the metadata form of the signed-manifest update-path rule and is parity-tested against it: live activation only when the train records no kernel or system-call-table change and both digests equal the running system's, soft reboot only inside the signed train window on a platform that offers it, and firmware reboot whenever firmware or tarboot changed. `planTrainReleaseDownload(release:holding:volumeReplaceable:)` applies the section 29.1 edition rule before object transfer: ask for the delta whose base is the inactive slot's published root when that edition exists, otherwise fall back to the whole image, and refuse that fallback when formatting the volume would destroy the running system image. `planTrainReleaseUpdate(release:running:holding:)` composes those rules with the update service's target slot and train-not-newer boundaries, deriving whole-volume replaceability from `RunningSystem.imageSlot` rather than trusting a separate caller answer. The signed manifest remains the authority at download and installation time.
        """#)

        DocText("Train release catalogs").docHeading(1).tocID("train-release-catalogs")

        DocText(#"""
        One mirror normally offers more than one train and may offer the same train for several kernel architectures. TRC1 is the small canonical discovery record `catalog.trc` at that mirror root. Each entry names a release prefix, copies the train, security version, kernel architecture, target system root, package size and digest a client needs for first selection, and binds the exact size and SHA-256 of the canonical TRM1 object at `<prefix>train.trm`. The train object tree `mirrorstage` produces is published at `<prefix>objects/`; that object-tree prefix is what a device's `HttpTrainSource` is configured with. Discovery therefore never requires downloading every train package before architecture and anti-rollback selection.
        """#)

        DocCode(#"""
        tarwin-package-pack catalog --output <catalog> \
          --release-prefix <path> --metadata <trm> \
          [--release-prefix <path> --metadata <trm>]...
        tarwin-package-pack catalogcheck --catalog <catalog> \
          --release-prefix <path> --metadata <trm> \
          [--release-prefix <path> --metadata <trm>]...
        """#, language: "sh")

        DocText(#"""
        Release prefixes are URL paths, never host paths: they start and end with `/`, use ASCII letters, digits, `-`, `.`, `_` or `~` inside non-empty path components and reject `.` and `..` components. Prefixes are disjoint publication namespaces: one prefix may not nest inside another, because every prefix owns the fixed `train.trm` and `objects/` names and overlap would make foreign-object validation ambiguous.
        """#)

        DocText(#"""
        Entries are independent of input order and canonicalize to kernel architecture ascending, then train version descending, then prefix bytes. One catalog is one linear channel: a release prefix may appear once, an architecture and train pair may appear once, one train carries the same security version on every architecture, and an older entry may not carry a higher security version than a newer entry for the same architecture. The record's trailing SHA-256 makes substitution self-evident, while `catalogcheck` derives the catalog from the same metadata objects again and requires the complete bytes to reproduce. Catalog emission never replaces an existing output and publishes by rename only after its bytes are synchronized.
        """#)

        DocText(#"""
        A catalog is discovery evidence, not installation trust. Its metadata digests bind TRM1 bytes and TRM1 binds package bytes; authenticating the train signer against enrolled roots remains the package validation gate.
        """#)

        DocText("Catalog-driven release selection").docHeading(1).tocID("catalog-release-selection")

        DocText(#"""
        Production discovery also has a consuming half. `mirrorselect` reads only the two bounded discovery documents: the canonical `catalog.trc` at the document root, then the `<prefix>train.trm` of the newest entry for the requested kernel architecture that satisfies the security floor. The selected metadata is accepted only when its size and SHA-256 are the catalog entry's exact binding and its decoded train, security version, architecture, system root and package identity match that entry. A release for another architecture, a missing entry, a security floor no entry satisfies, malformed catalog bytes or metadata the entry does not bind all fail closed before one image byte is requested.
        """#)

        DocCode(#"""
        tarwin-package-pack mirrorselect \
          --host <host> [--port <port>] [--root <path>] \
          --architecture <aarch64|x64|rv64> [--security-floor <version>]
        """#, language: "sh")

        DocText(#"""
        `mirrorfetchselected` composes that selection with package reconstruction. It performs the catalog and metadata round trips once, fetches the selected object tree through the device's range transport, authenticates the assembled publication under installation trust and publishes the reproduced archive only when it is exactly the package the selected metadata binds. The discovery proof and installation proof remain distinct: selection never trusts the catalog or metadata as signatures, and authentication never treats a signed train as proof that the mirror made it discoverable.
        """#)

        DocCode(#"""
        tarwin-package-pack mirrorfetchselected \
          --host <host> [--port <port>] [--root <path>] \
          --architecture <aarch64|x64|rv64> --output <archive> \
          (--release-root <root certificate DER> | --platform-root <der>)... \
          --boot-driver <archive member path>... \
          [--trust certified|standard] [--revocations <revocation member>] \
          [--now <unix seconds>] [--security-floor <version>]

        tarwin-package-pack mirrorfetchselectedcheck --package <archive> \
          --host <host> [--port <port>] [--root <path>] \
          --architecture <aarch64|x64|rv64> [--evidence <validation.tvv>] \
          (--release-root <root certificate DER> | --platform-root <der>)... \
          --boot-driver <archive member path>... \
          [--trust certified|standard] [--revocations <revocation member>] \
          [--now <unix seconds>] [--security-floor <version>]
        """#, language: "sh")

        DocText("Local mirror staging").docHeading(1).tocID("local-mirror-staging")

        DocText(#"""
        Before a mirror can serve a train, release automation has to produce the object payload tree it uploads at `<prefix>objects/`. Plain archive extraction is not that contract: it proves object digests but does not authenticate the train under installation trust. `mirrorstage` closes that pre-upload gap. It verifies and extracts the package only under a temporary sibling, authenticates the extraction end to end and cross-checks the archive header, then moves the exact tree into place atomically. An unauthenticated or incomplete train never appears at the operator-visible mirror root.
        """#)

        DocCode(#"""
        tarwin-package-pack mirrorstage --package <archive> --output <mirror-root> \
          (--release-root <root certificate DER> | --platform-root <der>)... \
          --boot-driver <archive member path>... \
          [--trust certified|standard] [--revocations <revocation member>] \
          [--now <unix seconds>] [--security-floor <version>]
        tarwin-package-pack mirrorlayoutcheck --package <archive> --mirror <mirror-root> \
          [--evidence <validation.tvv>] \
          (--release-root <root certificate DER> | --platform-root <der>)... \
          --boot-driver <archive member path>... \
          [--trust certified|standard] [--revocations <revocation member>] \
          [--now <unix seconds>] [--security-floor <version>]
        """#, language: "sh")

        DocText(#"""
        The output root must not exist: staging never merges into a tree that may carry stale objects. `mirrorlayoutcheck` authenticates the package again, then requires exactly the authenticated publication namespace and compares every object byte for byte in streaming passes. Extraction hashes one canonical object-tree transcript in the same pass that writes the authenticated objects — every path and declared size framed before its bytes in canonical archive order — and exact comparison carries that digest to the mirror tree. Validation evidence can therefore bind the upload payload itself rather than merely the package container. Missing, truncated, overlong or changed objects fail, as do foreign files or directories, links and other non-regular entries. The tree is deliberately exact rather than tolerant of `.DS_Store` or `._*` spill: it is the machine contract for what will be uploaded, so host metadata must be excluded before upload rather than carried into the mirror namespace. The multi-megabyte staging and validation benchmark in `MirrorValidationTests` prints both operation durations, so release CI has an operation-level performance signal for the pre-upload gate.
        """#)

        DocText("Complete mirror release document trees").docHeading(1).tocID("mirror-release-trees")

        DocText(#"""
        `mirrorstage` prepares only the object payload. The mirror document root a client discovers is the larger fixed namespace: `catalog.trc`, then for every release prefix the canonical `<prefix>train.trm` and the exact object tree at `<prefix>objects/`. `mirrorrelease` stages that complete tree from one or more authenticated train packages, and `mirrorreleasecheck` proves an operator-visible root is exactly what those same authenticated packages reproduce.
        """#)

        DocCode(#"""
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
        """#, language: "sh")

        DocText(#"""
        Every package's archive is verified, extracted and authenticated under installation trust before the output root appears. Its canonical TRM1 bytes are derived from the same digest-bound extraction that is staged, and the catalog is derived from those exact metadata bytes; metadata is never copied from a separately supplied file that could describe different bytes. The output root must not exist and is moved into place only after every object, metadata record and the catalog are complete. Input source order does not change the resulting tree: release prefixes are processed in byte order and catalog entries use the TRC1 canonical order. One shared `--revocations` member is convenient for several architectures of one train. A mirror population of several train versions can instead attach `--package-revocations <member>` immediately after a source's `--package`; that member overrides the shared member for that source alone, omitted sources use the shared member or their train's empty member, and validation rejects any member whose embedded train is not the package's train.
        """#)

        DocText(#"""
        Extraction, authentication and metadata derivation of independent releases are independent work on disjoint bytes, so every multi-release operation — `mirrorrelease`, `mirrorreleasecheck` and `mirrorsitecheck` — evaluates them in parallel bounded to the host's processor count. Results collect in canonical prefix order and the first failure reported is exactly the one a sequential pass reports, so output bytes, error identity and reports are unchanged; only the wall time release automation waits on a mirror of many trains changes.
        """#)

        DocText(#"""
        `mirrorreleasecheck` authenticates every package again, compares each `<prefix>train.trm` byte for byte with freshly derived metadata, validates each `<prefix>objects/` tree exactly as `mirrorlayoutcheck` validates an object payload, requires the exact whole-root namespace and finally requires `catalog.trc` to reproduce byte for byte. Foreign files or directories, `.DS_Store` or `._*` spill, links, missing objects, changed bytes, nested release prefixes and a substituted catalog all fail closed. The tree is a machine upload contract, so host metadata is excluded rather than tolerated. Its report carries a canonical complete-tree digest assembled from the catalog, canonical metadata and authenticated object digests validation already established; no artifact-sized object is reread solely for audit evidence. `--evidence` retains that validation as a TVV format-version-3 population record whose train-population digest binds every catalog train, architecture, security fact and release prefix, whose catalog-ordered policy digest binds each train's effective revocation member, and whose subject is the complete document tree. The benchmark in `MirrorReleaseTests` prints staging and validation durations for a multi-megabyte mirror tree, giving release CI an operation-level performance signal for the complete pre-upload layout gate.
        """#)

        DocText("Served-mirror object validation").docHeading(1).tocID("served-object-validation")

        DocText(#"""
        Neither the archive nor the release layout is what a device downloads: the mirror is. `tarwin-package-pack mirrorcheck` closes the distribution loop. It authenticates the package end to end under installation trust, then fetches every object of every edition from the mirror exactly as a device fetches it, over the same HTTP/1.1 range transport the update service composes (`HttpTrainSource`), and compares every delivered byte against the authenticated extraction.
        """#)

        DocCode(#"""
        tarwin-package-pack mirrorcheck --package <archive> \
          --host <host> [--port <port>] --prefix <path> [--evidence <validation.tvv>] \
          (--release-root <root certificate DER> | --platform-root <der>)... \
          --boot-driver <archive member path>... \
          [--trust certified|standard] [--revocations <revocation member>] \
          [--now <unix seconds>] [--security-floor <version>]
        """#, language: "sh")

        DocText(#"""
        `prefix` is the path the train's objects are published under, starting and ending with `/`, exactly as a device is configured with it; the port defaults to 80. The fetch covers the boot-set pair and the manifest, signature and image of the whole-image edition and of every delta edition under its `FROM-<base root>/` directory, for both slots. A conforming range response, the whole-object fallback, object-end answers and connection reuse behave exactly as they do on the device because the transport is the device's own implementation. Independent objects are independent byte streams, so validation transfers them in parallel bounded to the host's processor count; object workers claim the canonical sequence dynamically, each keeping one device-transport connection open across the same-slot objects it claims, writing no shared state, and results collect in the same canonical object order a sequential pass uses. Once a failure is stored, workers do not claim later objects that cannot supersede it, although transfers already in flight finish. Parallelism changes wall time, never the compared bytes, report shape or first failure identity.
        """#)

        DocText(#"""
        A mirror object that ends early, carries one byte past the authenticated end or serves one differing byte fails the check, as do coded responses and unreachable or stalled servers; release automation treats the upload as published only after this passes. Integrity never comes from the channel: even over a flawless connection the bytes are the authenticated publication's or they are rejected. The validation report carries the extraction-established canonical object-tree digest across the byte comparison, so `--evidence` binds the exact served payload without rereading large objects solely for audit output.
        """#)

        DocText("Served-mirror discovery validation").docHeading(1).tocID("served-discovery-validation")

        DocText(#"""
        `mirrorcheck` proves the object payload, but a device never starts from the objects: it discovers the train through `catalog.trc` at the mirror document root and the canonical metadata at `<prefix>train.trm` before selecting anything. `mirrordiscoverycheck` closes that half of the distribution loop.
        """#)

        DocCode(#"""
        tarwin-package-pack mirrordiscoverycheck --package <archive> \
          --host <host> [--port <port>] [--root <path>] --release-prefix <path> \
          [--evidence <validation.tvv>] \
          (--release-root <root certificate DER> | --platform-root <der>)... \
          --boot-driver <archive member path>... \
          [--trust certified|standard] [--revocations <revocation member>] \
          [--now <unix seconds>] [--security-floor <version>]
        """#, language: "sh")

        DocText(#"""
        `root` is the mirror document root's URL path, starting and ending with `/`; it defaults to `/`, the server root. `release-prefix` is the catalog layout prefix exactly as it appears in the catalog. The package authenticates end to end under installation trust first; discovery validation can never describe bytes the artifact did not authenticate. The canonical TRM1 metadata is derived from the authenticated extraction, then both documents are fetched as whole documents over the same plain HTTP/1.1 transport: the served `train.trm` must reproduce the canonical bytes exactly, and the served `catalog.trc` must decode as a canonical TRC1 record carrying an entry for this release prefix whose train, security version, kernel architecture, system root, package size and digest match the authenticated train and whose metadata size and SHA-256 bind the exact metadata bytes the mirror served.
        """#)

        DocText(#"""
        A tampered, truncated, overlong, coded or missing document, ambiguous framing such as a duplicate or non-decimal content-length field, a catalog without an entry for the prefix, an entry whose train facts diverge and an entry that does not bind the served metadata all fail closed. Discovery documents are small bounded records — a catalog caps at 1024 fixed-size entries — so each fetch is one bounded pass with a hard size ceiling a hostile mirror cannot stream past. With `--evidence`, the TVV subject is a digest of the exact catalog-byte-count/catalog/metadata-byte-count/metadata transcript rather than merely the selected entry, so the retained audit record binds the complete discovery boundary.
        """#)

        DocText("Complete served-mirror validation").docHeading(1).tocID("complete-served-validation")

        DocText(#"""
        `mirrorcheck` and `mirrordiscoverycheck` validate one release at a time, but a mirror is one channel whose catalog is canonical across every train and architecture it offers. `mirrorsitecheck` is the complete post-upload gate: it takes every release prefix/package pair the operator published, validates the served catalog, every metadata document and every object payload as one site.
        """#)

        DocCode(#"""
        tarwin-package-pack mirrorsitecheck \
          --host <host> [--port <port>] [--root <path>] \
          --release-prefix <path> --package <archive> \
          [--release-prefix <path> --package <archive>]... [--evidence <validation.tvv>] \
          (--release-root <root certificate DER> | --platform-root <der>)... \
          --boot-driver <archive member path>... \
          [--trust certified|standard] [--revocations <revocation member>] \
          [--now <unix seconds>] [--security-floor <version>]
        """#, language: "sh")

        DocText(#"""
        Every package authenticates end to end under installation trust before one served byte is accepted. Canonical TRM1 metadata is derived from each authenticated extraction, the canonical TRC1 catalog is derived from those exact metadata bytes, and the served `catalog.trc` must reproduce that catalog byte for byte. A foreign entry for a release the operator did not publish, a missing entry, a substitution, a canonical-order violation or a stale train fact is therefore a site validation failure rather than an uninspected unrelated release. Each served `<prefix>train.trm` must then reproduce its canonical bytes exactly. Only after the complete discovery surface passes are the large object payloads fetched from the release prefix's `objects/` tree below the document root through the device's own HTTP/1.1 range transport and compared byte for byte with the authenticated extractions.
        """#)

        DocText(#"""
        `root` is the document tree's URL path, starting and ending with `/` and defaulting to `/`; release prefixes remain the catalog layout prefixes inside that tree. Input source order is irrelevant: release reports are in prefix byte order and the catalog is the canonical TRC1 order. The command fails closed on duplicate or overlapping source prefixes, a tampered metadata document, a missing object, one changed object byte, transport coding and framing violations. Validation keeps each extraction private and removes it on every path; the discovery proof completes before any image object is fetched, so a broken catalog never costs an image transfer. Object payloads then form one flattened canonical sequence across every release, transferred by one bounded worker pool rather than one pool per release serially, so a short release cannot leave processors idle behind a long release's tail. Workers claim that sequence dynamically rather than receiving fixed contiguous partitions, so one large object cannot strand the rest of the pool; they reuse connections inside the same-slot, same-prefix runs they claim, and canonical byte comparison order plus first failure identity are unchanged. Once a failure is stored, workers do not claim later objects that cannot supersede it, although transfers already in flight finish. Its report also carries every payload's extraction-established tree digest and reconstructs the complete catalog/metadata/object document-tree transcript without another object pass; `--evidence` therefore emits the same TVV format-version-3 population evidence shape as local mirror-release validation.
        """#)


        DocText(#"""
        `evidencecheck` reproduces these network gates rather than trusting a stored digest. A served payload record takes `--package`, `--host`, optional `--port` and `--prefix`; a discovery record takes `--package`, `--host`, optional `--port`, optional `--root` and `--discovery-prefix`; and a complete-site record takes `--host`, optional `--port`, optional `--root` and the repeated `--release-prefix`/`--package` source pairs, plus any source-specific `--package-revocations` members used originally. The validator runs again and requires bit-for-bit structural evidence equality.
        """#)

        DocText(#"""
        Local mirror-release evidence and served mirror-site evidence are only one channel audit when they bind the same catalog population. `evidencesetmirrorgate` evaluates the TVE1 population carrying them: exactly one `mirror-release` and one `served-mirror-site` record must be present, their population counts and digests must be identical, and their exact first-publication lineage, complete document-tree subjects, first-train facts and canonical installation-policy digests must agree. A valid pre-upload tree for one catalog generation cannot therefore be paired with valid post-upload evidence for another generation merely because both validations succeeded.
        """#)

        DocText("Train package reconstruction from a served mirror").docHeading(1).tocID("package-reconstruction")

        DocText(#"""
        Every downstream artifact contract of this package — carried media, bootable recovery images, release layouts and the macOS transports — begins from the authenticated train package archive, but the archive itself is not an object the mirror serves: a mirror publishes the object payload tree and the discovery documents. `mirrorfetch` closes that reproduction loop without changing the mirror namespace. Because TPK1 packing is canonical, the archive is exactly reproducible from the object tree the mirror already serves, and the served TRM1 metadata binds the archive's size and whole-object SHA-256.
        """#)

        DocCode(#"""
        tarwin-package-pack mirrorfetch \
          --host <host> [--port <port>] [--root <path>] --release-prefix <path> --output <archive> \
          [--evidence <validation.tvv>] \
          (--release-root <root certificate DER> | --platform-root <der>)... \
          --boot-driver <archive member path>... \
          [--trust certified|standard] [--revocations <revocation member>] \
          [--now <unix seconds>] [--security-floor <version>]
        tarwin-package-pack mirrorfetchcheck --package <archive> \
          --host <host> [--port <port>] [--root <path>] --release-prefix <path> \
          [--evidence <validation.tvv>] \
          (--release-root <root certificate DER> | --platform-root <der>)... \
          --boot-driver <archive member path>... \
          [--trust certified|standard] [--revocations <revocation member>] \
          [--now <unix seconds>] [--security-floor <version>]
        """#, language: "sh")

        DocText(#"""
        `root` is the mirror document root's URL path, starting and ending with `/`; it defaults to `/`, the server root. `release-prefix` is the catalog layout prefix the release is published under inside that root, also starting and ending with `/`. The metadata document is fetched whole from the release prefix below the document root at `train.trm`, and the canonical catalog at the document root must carry an entry for that exact prefix whose train facts match the metadata and whose size and SHA-256 bind the metadata bytes. Discovery failure therefore costs no image transfer. Only then is every object of both slots and every edition the metadata names fetched through the device's own HTTP/1.1 range transport from the release prefix's `objects/` tree, exactly as a device fetches it. Object transfer is bounded before authentication: manifests use the fixed manifest record size, signatures use the device transport's signature capacity, images use the exact byte counts their TRM1 edition records publish, and boot-set archives cannot exceed the bound package byte count. The first excess byte is a reconstruction failure, so a hostile mirror cannot turn package reconstruction into an unbounded staging write. Object transfers are independent and their destination files disjoint, so they run in parallel bounded to the host's processor count after edition directories are staged; workers claim that sequence dynamically rather than receiving fixed partitions, while each worker reuses one device-transport connection across the same-slot objects it claims; fetched byte counts and first failure identity remain those of canonical sequential object order. A stored failure closes the shared queue to later unstarted objects, which cannot supersede it, while transfers already in flight finish.
        """#)

        DocText(#"""
        The assembled publication authenticates under installation trust exactly as `tarwin-package-check` validates a served directory before one output byte is written; a mirror serving bytes that are no authentic train fails there. The canonical archive is then reproduced from the authenticated tree and must be exactly the package the served metadata binds by size and SHA-256: a mirror whose objects authenticate as one train but whose metadata describes another, or whose objects do not reconstruct the bound package, never produces output. Archives published before shared object extents reproduce in canonical format version 1, because both spellings remain implementable; everything newer reproduces in format version 2. The output must not already exist and is published atomically by the pack contract; a failed reconstruction leaves no output behind.
        """#)

        DocText(#"""
        Initial reconstruction is itself a complete validation of the output it publishes, so `mirrorfetch --evidence` retains the same lineage-bound operation evidence as the return-path check: the archive just written is the exact authenticated canonical reconstruction. `mirrorfetchcheck` closes the return path for a retained artifact. It performs the same bounded object transfer, installation-trust authentication and canonical reconstruction into private temporary storage, then byte-compares that reproduction with the package passed as `--package`, using the reproduction-established whole-object digest rather than confusing the TPK1 pre-trailer metadata digest with the complete artifact object digest. The retained archive is never replaced or written beside. A missing, linked, truncated or mutated archive, a valid archive of another train, changed served bytes or a discovery chain that no longer binds the same reconstruction all fail closed. Success means the local artifact and the mirror's current object tree are exactly one canonical TPK1 package; it is a complete validation operation, not a digest-only comparison. `--evidence` retains that success as a lineage-bound TVV record whose exact package-object binding is the compared complete archive object and whose outcome binds the authenticated publication, canonical metadata, transfer population and archive format spelling.
        """#)

        DocText(#"""
        Catalog-driven reconstruction has the same return path. `mirrorfetchselectedcheck` resolves the newest entry for the requested architecture and security floor, performs the same bounded reconstruction into private temporary storage and byte-compares it with the retained archive without mutating that archive. Both `mirrorfetchselected` and `mirrorfetchselectedcheck` can retain the distinct `served-mirror-selected-fetch` operation evidence: the outcome binds the catalog population count and bytes, exact selected entry and selected TRM1 document beside the authenticated publication, object transfer population and TPK1 format spelling. `evidencecheck` reruns catalog selection with the architecture recorded in the evidence and the retained policy floor, reconstructs and compares the retained archive again, and therefore fails if the mirror now selects another release even when that other release is itself valid.
        """#)

        DocText(#"""
        Installation trust comes from the signed manifests inside the fetched objects, never from the channel or the metadata. The reconstruction is exactly what the mirror serves: metadata is discovery evidence, so a mirror that consistently drops a delta edition from both its metadata and its object tree reproduces the smaller publication it describes. Release automation holding the original artifact digest detects that substitution by comparing it against the reproduced digest the report carries; `mirrorfetchcheck` performs that comparison as validation rather than trusting a filename or a previous fetch.
        """#)
    }
}
