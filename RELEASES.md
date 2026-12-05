# Weekly release notes

This file is published in the open-source mirror. It documents the public
release contract and the monorepo's release-note rotation without naming
unpublished projects; keep that boundary when editing it. The rotation
commands near the end require the full monorepo and are maintenance
instructions, not something a mirror user needs in order to consume or
validate a mirror release.

Alight is a monorepo. Its Tessera OS package directories under
`tessera-packages/` (including the `tessera` system integration directory)
each own a `RELEASE.md`, but share a single
`tessera-packages/RELEASE_TEMPLATE.md` and the single
`tools/start_release_week.py` rotation script. Do not copy the template or script
into individual Tessera packages.

Existing release-tracked projects in `apps/`, `kira-packages/`, `languages/`
and `swift-packages/` retain their current templates and release-note
conventions.

## Tarwin development trains

The Tarwin kernel packages under `tessera-packages/tarwin/` are SwiftPM
packages, not Kira packages: they carry no `package.kira` and no per-package
`RELEASE.md`, and the weekly rotation script never touches them. Their release
record is the single `tessera-packages/tarwin/TARWIN-CHANGES.md`, one section
per development train (`YY.month.week-of-month`, for example `26.11.1`) with
the train's additions, removals and semantic changes. A train is appended when
it is cut, not rotated weekly; until a train is certified the file says so in
its heading. Keep every claim there tied to source changes and validation
actually performed, the same standard as the weekly notes.

### Train release layout, metadata, discovery and mirror validation

Release automation ships a train as the self-contained layout produced by
`tarwin-package-pack release`: the reproducible `TPK1` package archive
`train.tpk`, its canonical `TRM1` metadata `train.trm`, the deterministic
bootable recovery volume image `recovery.img`, the deterministic
GPT-partitioned physical recovery disk image `recovery-disk.img` carrying
that same volume as its sole EFI System Partition, the exact authenticated
recovery boot-set pair (`recovery.tir` with `recovery.sig`) and the canonical
`TRL1` format-version-2 inventory `release.trl`. The physical disk image
uses a protective MBR and GPT, with disk and partition identifiers derived
from the authenticated target system root rather than host or random state.
The inventory binds the train and security versions plus the size and
whole-object SHA-256 of the six artifacts it inventories, so a mirror can
detect a missing, truncated or substituted artifact before validating the
large images. Staging the same authenticated input twice produces the same
bytes for every artifact and the inventory on every host.

`tarwin-package-pack releasecheck` authenticates the train and recovery pair
from the layout, validates the recovery volume and physical disk images byte
for byte against the authenticated pair and train, requires every
deterministic artifact to reproduce from the authenticated extraction and
rejects foreign objects other than the `.DS_Store` and `._*` metadata names
macOS adds to browsed or copied directories. The fixed namespace means a
stale or unrelated file beside the train fails release validation instead of
being published unnoticed.

The release directory is the install contract, but macOS user-mode tools
move directories poorly: Finder copies can add metadata files and ordinary
file transfer does not preserve artifact boundaries. `tarwin-package-pack
macosarchive` turns an authenticated release layout into one canonical
uncompressed ZIP64 transport archive that Finder, Archive Utility and
`ditto` unpack natively. Emission validates the complete layout first, then
streams each artifact once while recomputing its SHA-256 against the
authenticated inventory, so a file replaced after validation cannot ride
through the copy. Entries are exactly the six release artifacts followed by
`release.trl` encoded from that inventory, in that order, at the archive
root: no directory entries, comments, padding, permissions, host timestamps
or compression, so one authenticated input produces one byte sequence on
every host. `tarwin-package-pack macosarchivecheck` requires that exact
canonical spelling, checks every member's CRC-32 while extracting into a
private directory and validates the extraction exactly as `releasecheck`
validates a release layout. The ZIP checksums are transport integrity only;
installation trust still comes from the signed train and recovery boot set.

`tarwin-package-pack macosimage` emits the macOS-native attachable transport
for the same authenticated layout: one read-only uncompressed UDIF image.
Its media bytes are a deterministic MBR-partitioned disk whose single FAT16
or FAT32 volume carries exactly the six release artifacts followed by
`release.trl` at the volume root in canonical order. The package formats the
volume itself with epoch timestamps; no host disk-image, partition or
formatting tool participates, so one authenticated input produces one byte
sequence on every host. Emission validates the layout first and re-checks
every artifact digest in the same pass that copies it into the volume. The
UDIF checksums let macOS detect transport corruption, but they are transport
integrity only rather than installation trust. `tarwin-package-pack
macosimagecheck` requires the exact UDIF, partition-table, filesystem and
root-namespace spelling, extracts the volume into a private directory and
validates that extraction exactly as `releasecheck` validates a release
layout, then requires the inventory to imply the same deterministic geometry
and disk length. Finder metadata, foreign entries and other writes therefore
fail rather than passing as a Tarwin release image. Like the ZIP transport,
the disk image is a transport for the install contract, not a seventh
inventoried release artifact.

Release automation can publish those three representations as one family
with `tarwin-package-pack releasebundle`. A bundle is one directory whose
fixed namespace is `release/` (the complete install layout), `release.zip`
(its canonical macOS ZIP64 transport) and `release.dmg` (its canonical
macOS UDIF transport). Staging authenticates the train and recovery pair
once before the layout is written, derives both transports from that same
staged layout and publishes the whole bundle by one atomic rename; the
output must not already exist. The transports remain transports rather
than additional install artifacts, but the bundle closes the family
ambiguity separate outputs otherwise have: validating three loose files
can prove that each is authentic without proving all three carry the same
train. `tarwin-package-pack releasebundlecheck` therefore validates the
layout end to end, validates both transports end to end and requires each
transport's authenticated inventory and release report to equal the
layout's exactly. A ZIP or disk image for another train, security version
or recovery pair fails as a mixed family even when it is a valid Tarwin
transport on its own; foreign, missing, linked or otherwise non-regular
bundle objects fail before validation, apart from the `.DS_Store` and
`._*` metadata names macOS can add at the bundle root.

`tarwin-package-pack metadata` writes the canonical `TRM1` format-version-2
release metadata record: the train and security versions, target system root,
kernel architecture, kernel and system-call-table digests, package size and
digest, and every image edition's base root, image size and digest. A mirror
or device can make an update decision from that small record without
downloading the archive; in particular it never offers an update artifact for
the wrong kernel architecture.

Emission verifies the archive end to end, decodes the signed manifests it
carries and cross-checks the claimed boot-set archive, detached signature,
kernel member digest, image size and image digest against the archived
objects. The kernel architecture is read from both boot-set kernel images and
emission refuses mixed architectures. `tarwin-package-pack metacheck`
byte-compares a served archive/metadata pair, so reproduction is part of
release validation. `TRM1` is evidence about the archived bytes and
architecture, not signer authentication; authenticating the train's signers
against enrolled roots remains `tarwin-package-check`'s contract.
`TARWIN-CHANGES.md` stays the human-readable release record, `TRM1` the
machine-read update record, `TRC1` the machine-read mirror discovery record
and `TRL1` the machine-read layout inventory; each serves a distinct
contract.

`tarwin-package-pack catalog` writes the canonical `TRC1` format-version-1
discovery record for a mirror root when a channel offers more than one train
or one train for several kernel architectures. Each entry names a release
prefix and copies the train, security version, kernel architecture, target
system root and package size and digest needed for first selection. It also
binds the exact byte count and SHA-256 of the `TRM1` object at
`<prefix>train.trm`; the train object tree staged with `mirrorstage` is
published at `<prefix>objects/`, and that object-tree prefix is what a
device gives `HttpTrainSource`. A client can therefore select an
architecture-compatible train and apply the channel's anti-rollback ordering
before downloading train objects.

Release prefixes are URL paths, never host paths: they start and end with
`/`, use only ASCII letters, digits, `-`, `.`, `_` or `~` inside non-empty
components and reject empty, `.` and `..` components. Entries are emitted in
one canonical order independent of input order: kernel architecture
ascending, then train version descending, then prefix bytes. One catalog is
one linear channel, so a prefix or an architecture/train pair may appear
once, one train must carry the same security version on every architecture
and an older entry may not carry a higher security version than a newer
entry for that architecture. The trailing SHA-256 covers every preceding
catalog byte. Emission never replaces an existing output and publishes by
rename only after its complete bytes are synchronized.
`tarwin-package-pack catalogcheck` parses those invariants rather than
trusting the file shape, derives the catalog from the same metadata objects
again and requires the complete bytes to reproduce.

`TRC1` is discovery evidence, not installation authentication: its metadata
digests bind the exact `TRM1` bytes and `TRM1` binds package bytes, while
signer authentication remains the end-to-end package validation gate.

The object tree itself is produced by publication, the release step that
signs the boot sets of slots A and B and writes them, the whole system
image and a delta from each earlier system volume inside the signed train
window, each with a signed manifest for each slot, under the names a device
asks for. The window bounds publication as well as the kernel: a train
carrying more delta bases than the window is refused before a base, boot
set or image byte is read or written, so release machinery chooses the
recent bases it means to carry rather than letting every retained volume
become another signed edition, and devices outside every published base
take the whole image. The kernel-change record is computed from the
previous train's manifest, and a publication already in the output is
withdrawn before its replacement so no stale signed edition survives beside
the new one.

Publication is crash durable, not merely visibly atomic. Every object is
streamed under a temporary name beside its destination, synchronized,
renamed over its final name and synchronized again, and after the rename
the object's parent and every ancestor directory entry leading to it are
synchronized, so a power cut at any point still leaves either the old
object or the whole new one. A partial object an interrupted publication
left behind is removed under its temporary name before replacement
streaming starts — never by recursive namespace removal, so damage or
interference that placed a directory there is a refusal rather than the
deletion of unrelated objects — and an alias synchronizes its temporary
object before rename. One publication directory admits one hosted
publisher at a time: the sink holds an exclusive advisory lock of the
publication directory itself for its whole life, opening it — and creating
it when the first publication has not made it yet — rather than any lock
file, so the exclusion adds no object a server of the tree could mistake
for train content. A directory another hosted publisher holds, or a volume
that cannot take the lock, refuses every publication operation: without
mutual exclusion two publishers can interleave withdrawals and replacement
renames into a train neither one wrote. Because these guarantees belong
to the final medium rather than to one staging copy, a train can also be
published directly
into `\EFI\TARWIN\TRAIN` on writable FAT recovery or removable media
through the same temporary-then-rename ordering; FAT has no hard links, so
an alias copies the already ended object through the same path. Withdrawal
on FAT removes only the train's exact manifests and `FROM-<64 lowercase
hex digits>` edition directories before synchronizing: other files on
recovery media are not the publisher's. The medium is treated as an
existing raw FAT volume image or device the publisher never truncates,
formats or partitions, written as exact positional byte ranges; a
read-only, dirty or non-FAT volume and a range beyond the medium's end all
refuse publication before it starts.

Before upload, release automation stages the mirror's exact document tree
with `tarwin-package-pack mirrorstage`. Staging extracts the package only
under a temporary sibling, authenticates the extraction end to end under
installation trust, cross-checks the archive header and only then moves the
tree atomically to the operator-visible output. The output must not already
exist, so staging never merges into a tree that may carry stale objects and
an unauthenticated or incomplete train never appears at the mirror root.
`tarwin-package-pack mirrorlayoutcheck` authenticates the package again and
requires the prepared tree to be exactly that authenticated publication
namespace: foreign files or directories, links and other non-regular entries
fail before comparison, then every object is byte-compared in one streaming
pass read to end of file rather than trusting a size sampled before the
pass: overlapping corruption fails at its exact byte, and a missing,
truncated, overlong or changed object fails before upload. The tree
intentionally does not tolerate `.DS_Store` or `._*` metadata spill; those
host artifacts must be excluded rather than carried into the mirror
namespace.

`mirrorstage` prepares one train's object tree, but the mirror root a device
discovers is larger than any one object tree: the fixed discovery catalog
`catalog.trc`, then for every catalog release prefix the canonical
`<prefix>train.trm` metadata object and the train object tree at
`<prefix>objects/`. `tarwin-package-pack mirrorrelease` stages that complete
document tree for one or more trains in a single authenticated operation
rather than leaving operators to assemble three separately correct pieces
into an incorrect namespace. Each package is extracted only inside a hidden
staging sibling of the output, authenticated end to end under installation
trust with its archive header cross-checked, and its `TRM1` metadata is
derived from those same extracted bytes, never from a second copy of the
package. The catalog is then derived from exactly those metadata bytes, and
the root appears at the operator-visible output only by one atomic rename
after every object, metadata object and the catalog is complete; the output
must not already exist, so a partially staged or unauthenticated release set
never becomes visible. Release prefixes are disjoint URL namespaces: each
must satisfy the catalog prefix spelling, duplicates are refused and one
prefix may not nest inside another, because a nested release would appear
inside another release's fixed `train.trm`/`objects/` contract.
`tarwin-package-pack mirrorreleasecheck` validates a prepared or served-tree
mirror root against the same authenticated packages: each `<prefix>train.trm`
must reproduce byte for byte before the large object tree is examined, every
object tree is byte-compared under the exact `mirrorlayoutcheck` streaming
contract, the whole root must be exactly the expected namespace of catalog,
metadata and objects — a foreign file, foreign directory, metadata spill,
link or other non-regular entry fails validation rather than being uploaded
as part of the machine contract — and `catalog.trc` must reproduce from the
releases it discovers. Both operations report the canonical catalog, the
authenticated train reports in catalog entry order and the object, metadata
and catalog byte counts, so the run summary is itself evidence of what the
mirror carries.

Neither the package archive nor its self-contained release layout is what a
device downloads: update objects are served behind an HTTP/1.1 mirror.
`tarwin-package-pack mirrorcheck` closes that distribution loop. It
authenticates the train package end to end under installation trust, then
fetches both slots' boot-set pair and every manifest, signature and image of
the whole-image edition and every `FROM-<base root>` delta edition through
the same `HttpTrainSource` range transport the update service composes on a
device. Every delivered byte is compared with the authenticated extraction,
including a probe at each object's end. A truncated, overlong or substituted
object fails the check, as do coded responses and unreachable or stalled
servers; object integrity comes from the signed manifests, never from the
channel. The mirror prefix uses the device's exact spelling, starting and
ending with `/`, and the port defaults to 80. Release automation treats
the object-payload half of an upload as published only after this check
passes.

`mirrorcheck` proves the object payload, but a device never starts from the
objects: it discovers the train through `catalog.trc` at the mirror document
root and the canonical metadata at `<prefix>train.trm` before selecting
anything. `tarwin-package-pack mirrordiscoverycheck` closes that half of the
distribution loop. The package authenticates end to end under installation
trust first, so discovery validation never describes bytes the artifact did
not authenticate. The canonical `TRM1` metadata is derived from that
authenticated extraction, then both documents are fetched as bounded whole
documents over the same plain HTTP/1.1 transport. The mirror document root
is a URL path starting and ending with `/` and the release prefix is the
catalog layout prefix exactly as it appears in the catalog. The served
`train.trm` must reproduce the canonical metadata bytes exactly, and the
served `catalog.trc` must decode as a canonical `TRC1` record carrying an
entry for that prefix whose train, security version, kernel architecture,
system root, package size and digest match the authenticated train. The
entry's metadata size and SHA-256 must bind the exact metadata bytes the
mirror served. A tampered, truncated, overlong, coded or missing document,
a catalog without the prefix, an entry whose train facts diverge and an
entry that does not bind the served metadata all fail closed. Discovery
documents are small bounded records, so each fetch carries a hard size
ceiling a hostile mirror cannot stream past. Object-payload validation and
discovery-document validation are separate halves of the same mirror
release contract: a train mirror is publication-complete only when both
checks pass.

`mirrorcheck` and `mirrordiscoverycheck` validate one release at a time,
but a mirror is one channel whose catalog is canonical across every train
and architecture it offers. `tarwin-package-pack mirrorsitecheck` is the
complete post-upload gate: it takes every release prefix/package pair the
operator published and validates the served catalog, every metadata
document and every object payload as one site. Every package authenticates
end to end under installation trust before one served byte is accepted.
Canonical `TRM1` metadata is derived from each authenticated extraction,
the canonical `TRC1` catalog is derived from exactly those metadata bytes
and the served `catalog.trc` must reproduce that catalog byte for byte. A
foreign entry for a release the operator did not publish, a missing entry,
a substitution, a canonical-order violation or a stale train fact is a
site validation failure rather than an uninspected unrelated release. Each
served `<prefix>train.trm` must then reproduce its canonical bytes exactly.
Only after the complete discovery surface passes are the large object
payloads fetched through the device's own HTTP/1.1 range transport and
compared byte for byte with the authenticated extractions. Input source
order is irrelevant: release reports are in prefix byte order and the
catalog is in canonical `TRC1` order. The command fails closed on duplicate
or overlapping source prefixes, tampered metadata, a missing object, one
changed object byte and transport coding or framing violations. Validation
keeps each extraction private and removes it on every path; the discovery
proof completes before any image object is fetched, so a broken catalog
never costs an image transfer.

The mirror serves object payloads and discovery documents, not the `TPK1`
package archive from which release layouts, recovery media and macOS
transports are staged. `tarwin-package-pack mirrorfetch` closes that
reproduction loop for an operator working away from the release automation
host. It fetches `<prefix>train.trm` as bounded discovery evidence, uses
its edition inventory to fetch both slots' boot-set pairs and every whole
or delta edition's manifest, signature and image through the same HTTP/1.1
range transport a device uses, and assembles them only in private staging.
The assembled publication authenticates under installation trust exactly
as a locally served train extraction authenticates. Its train, security
version, target system root, kernel architecture, kernel digest and delta
editions must then be the facts the served metadata describes. Because
`TPK1` packing is deterministic, the authenticated tree is packed again
and the reproduction must match the served metadata's bound package size
and whole-object SHA-256 exactly, using the current format-version-2
spelling or the older format-version-1 spelling for trains published
before shared extents. Only that exact reproduction is left at the output,
which must not already exist; a transport failure, an inauthentic object,
metadata describing another train or an archive mismatch produces no
release artifact. This proof is against the metadata the mirror itself
served: a mirror that consistently omits a delta edition from both its
metadata and object tree reproduces the smaller publication it describes,
so release automation holding the original artifact digest still compares
the fetch report against that digest when it needs the original train
rather than merely an authentic described one.

Extraction, authentication and metadata derivation of independent releases
are independent work on disjoint bytes, so `mirrorrelease`,
`mirrorreleasecheck` and `mirrorsitecheck` evaluate them in parallel
bounded to the host's processor count. Results collect in canonical prefix
order and the first failure reported is exactly the one a sequential pass
reports. Output bytes, error identity and reports are unchanged; the wall
time release automation waits on a mirror of many trains is not.

- **`RELEASE.md`** describes actual changes for the release week, not a
  cumulative changelog. Keep claims tied to source changes and validation
  actually performed. Historical notes are available in Cairn history.
- **`RELEASE_TEMPLATE.md`** provides Markdown placeholders for the weekly
  heading and dates, and the shared Tessera template additionally supplies
  `{{PROJECT}}` from the package name or its previous notes.

## CI releases and package versions

**Do not bump `package.kira` versions to rotate release notes.** Release-note
rotation never changes a package manifest and never publishes anything.

Day-to-day binaries do not come from tagged releases. Main mirror pushes are
synthetic Cairn backports that can arrive seconds apart, but they are also
the one trigger GitHub reliably delivers on the mirror, so every
default-branch push starts a batched `ci.yml` validation. The hourly and
weekly schedules remain redundant backstops rather than the chain's driver,
and a push to another branch keeps its event-local range rather than joining
the default branch's checkpoint chain. Once a green checkpoint exists, a
default-branch push, a scheduled batch or a manual dispatch whose `full`
input is false diffs the newest reachable green push, scheduled or manual
validation on the same branch to the current head: a checkpoint is accepted
only when GitHub's comparison API proves the tested head descends from it,
the scan walks green batched runs newest-first, and a green run left behind
on rewritten or force-pushed mirror history is skipped rather than diffed
backwards. When the comparison instead proves the tested head is an ancestor
of a newer green run's head, that newer endpoint validation is not evidence
for the older tree: incremental validation diffs net endpoints, and an
intermediate package state can be invisible there after another change or a
revert. The scan therefore continues to an older green checkpoint this head
descends from, and the late batch still reaches a complete verdict over its
own validation range rather than passing as a no-op. A failed checkpointed
batch never becomes a checkpoint, so the next delta still contains that
batch's range. Before the first green checkpoint the chain restarts from the
parent of the oldest push, scheduled or manual batch found in the bounded
scan of GitHub's batch history, so a failed first batch remains inside every
later range; only when no earlier batch is visible does a genuinely first
batch bootstrap from the tested commit's parent. If that checkpoint scan
cannot be completed — an API outage, a scan that overruns its hard time
budget or a base that cannot be confirmed as an ancestor of the tested head —
detection treats every package as dirty rather than risking an unvalidated
gap, while a scan that produces no deliberate answer at all is a detector
defect that fails the run instead of silently paying the full matrix on
every batch. A cadence-driven full matrix is the whole-tree backstop for
default-branch pushes and scheduled batches. A manual dispatch defaults to
the full matrix. Pull requests still receive an independent verdict against
their own base. When a main validation range dirties a package
registered in `releaseProducts`, `ci.yml`'s `binaries-linux` jobs build its
registered executable products release-mode and upload them as Actions
artifacts for both Linux x86_64 and Linux aarch64. Those artifacts belong to
the run that built them and expire after 30 days. The matrix groups a
package's products by architecture into build-job chunks sized to the fixed
upload fanout, so the products of one chunk share the checkout and
incremental release object tree and every chunk reuses the package's shared
cache namespace, but the distribution contract is unchanged: upload fans out
into one `<product>-linux-<arch>` artifact per product. An incremental run
does not carry artifacts for packages its range did not dirty, so the
current binary for an undisturbed package is on the latest main validation
run whose dirty closure included it and whose binary leg for that product
succeeded, not automatically on the newest validation run. GitHub CI and
tagged release builds both run on Linux. Build macOS products locally.

Those binary jobs are incremental without being cache-trusting. SwiftPM object
caches are split by purpose and keyed by architecture, a content fingerprint
of the compiler, linker, Swift runtime modules, clang resources and system
package inventory, and a fingerprint of the package's local dependency
closure. Because `swift:` image tags are mutable even when their version text
is not, the content fingerprint is the toolchain input. Toolchain symlinks
contribute their target text plus the content of a live readable target, so a
dangling or looping link cannot break the probe merely by being dereferenced.
If the probe still cannot prove the fingerprint, the leg compiles cold with
caching disabled: the cache is an optimisation, never the revision's verdict.
When the probe succeeds, restore prefers the newest generation for exactly
that input and then any generation for the same package and toolchain.
An unchanged input does not save a duplicate generation. When a package has
external dependency resolution that its own `Package.resolved` does not pin,
or a manifest interpolates a local dependency path the static graph cannot
fingerprint, same-input reuse is disabled so an invisible input cannot hide
inside the cache. A successful build saves only when no same-input generation
was restored or a corrupted restore had to be rebuilt, and every save uses a
unique generation key because cache entries are immutable, so the rebuilt
tree supersedes the poisoned one in later prefix restores. A restore that
fails outright can already have extracted part of the archive into the
package, so the leg discards any partial `.build` tree before compiling and
forces a replacement generation after the clean rebuild even when the failed
restore still reported a same-input matched key; grouped release-binary
products come from one tree, never a mixture of partial-cache and rebuilt
objects. Cache restore and save failure is outside the run's verdict. A
compile or test failure carrying incremental-cache corruption signatures is
retried once from a clean tree; genuine compile errors match no corruption
signature, fail once and stay red.

A cadence-driven full matrix, whether started by a default-branch push or a
schedule, and an explicit full manual dispatch are the exception to
restoration: they do not restore incremental object trees.
Exact reuse can leave unchanged inputs uncompiled, so the environmental
backstop would otherwise only relink and test what a previous environment
compiled. Those cold builds still save their green trees for later incremental ranges.

Registration alone does not make a package buildable in the mirror. Before
matrix creation the workflow omits a package whose transitive local
dependency closure is absent from the public checkout and reports that
omission in the run summary. The omission is a mirror boundary verdict only
while the missing tree is one the mirror never published: detection
classifies each absent dependency against `GITHUB_MIRROR_ALLOW_LIST.txt`,
and a dependency missing under an allow-listed tree means the validation
range deleted or renamed it, or the mirror export itself is inconsistent.
That range must not pass green through the omission of its broken dependents,
so detection fails the run and names the package and the missing dependency
instead. The allow list rather than the range diff is the oracle, so the
verdict holds on every everything-dirty fallback, whatever its cause. One
fallback is deliberate even when a diff exists: deleting or renaming any
`Package.swift` removes the current-checkout graph node that would map the
deletion back to its package and reverse-close over the dependents the removal
may have broken, so detection treats every covered package as dirty rather than
risking a green run that exercises none of them. Rename detection stays off
in the validation diff itself: a cross-package move is a deletion plus an
addition, so the package whose tree lost the file and its reverse dependency
closure cannot go unbuilt. Object type changes stay in the diff as well,
because replacing a source file or manifest with a symlink, submodule or
another object type removes or changes a compile input rather than being no
work.

Matrix filtering also fails closed rather than converting automation defects
into no-work passes. A missing detector output or malformed matrix entry
fails the run; in particular the `tests` boolean is required so a build
cannot silently lose its test step. A matrix package whose own manifest is
absent is a detection or export failure even when that package sits outside
the mirror boundary. An unsupported Linux runner/architecture pair, a cache
slug shared by two packages or a release-product name outside the artifact
and shell-word contract is refused before a leg can strand in a runner queue,
one package's incremental objects can be restored into another or a product
can break artifact and file naming. Duplicate Linux artifact names are
refused before one binary can overwrite another, while a product set wider
than the workflow's fixed upload fanout is chunked into another matrix row
that fits the upload slots rather than refused, so a product can never be
built with no artifact upload.

The Cairn client ships from `infrastructure/cairn-external`. Its GitHub
builds install FUSE headers in the Linux container. Two published packages
sit outside the buildable closure: the Tessera system-build preflight checks under
`tessera-packages/tessera/build/` (`tarwin-profile` and `tarwin-stage0`) are
macOS host tools that compile against the Swift compiler toolchain the
mirror does not publish, so closure filtering omits them from every Linux
matrix and reports the omission rather than failing. Their omission is a
mirror boundary verdict, not a broken export: every other local dependency
of theirs resolves inside the fully mirrored `tessera-packages` tree.

The high-frequency workflow runs on pull requests, pushes, manual dispatches
and two schedules. Default-branch pushes are the checkpoint chain's driver
because mirror backports are the one trigger GitHub reliably delivers here;
the hourly and weekly schedules remain redundant backstops. A push to another
branch diffs the event's recorded preceding head and remains prompt feedback
for that branch rather than joining main's batching chain. A pull request
validates its exact merge input: when the checkout is the merge commit GitHub
created, detection diffs that commit against its first parent, the
base-branch head GitHub merged into, so a base branch that advanced after
the event cannot pull unrelated base changes into the range. A non-merge head
checkout falls back to the event's recorded base. Pull-request artifacts are
review evidence, not the binary distribution channel, and pull requests never
become validation checkpoints because their merge commits are ephemeral
rather than durable mirror history. The default-branch push chain uses the
checkpoint chain described above, with batching inside each run's validation
range rather than across runs. Overlapping synthetic mirror commits can
therefore produce overlapping validation ranges, but no push is retired,
coalesced or skipped because another queued or in-flight batch covers the
same commits. A late batch chooses the newest reachable green checkpoint
that is an ancestor of its own head and still completes validation over its
own range, so every pushed tree receives its own verdict even when that
duplicates work a neighbouring run also performs.

The full-matrix cadence is artifact-based because schedule payloads do not
identify their cron entry, queued runs can start late and pushes are now the
chain's driver. Both default-branch pushes and scheduled batches consult the
full-validation checkpoint artifact before choosing an incremental base. A
green full run started by either event publishes that checkpoint; when it is
absent, untrusted, unreadable or older than the cadence slack, a later push
or scheduled batch becomes full unless a live one-day attempt lease is
throttling a full-matrix retry. Both artifact lookups verify that the owning
run belongs to this workflow on the same branch, and the checkpoint must
come from completed success. The lease never becomes green evidence, and
only push and scheduled runs publish the full-validation attempt or
checkpoint artifacts, so a manual full dispatch cannot reset main's
whole-tree clock. An explicit full manual dispatch also has no validation
base, so detection treats every package as dirty. A successful full run
therefore rebuilds every registered Linux product whose package closure is
present on both architectures and refreshes the 30-day artifact retention
window even when no validation range touched the package, while giving the
closure-complete Linux matrix a standing verdict on environmental drift
(toolchain, runner-image and dependency-host changes) outside any individual
range.

Every CI run is independent: `ci.yml` deliberately has no concurrency group,
so a later dispatch never retires a queued or in-flight validation, matrix
fan-out bounds only how many legs run at once, and every job carries a
bounded timeout. Detection enforces that uncancelled shape before choosing
a validation base: a workflow or job `concurrency` key, a job without a
bounded `timeout-minutes`, a matrix strategy that does not explicitly set
`fail-fast: false`, a job-level `continue-on-error` or a `ci` aggregate that
does not run unconditionally over detection and both matrix results fails the
run. Step-level `continue-on-error` remains legitimate on retried
environmental operations; the failure is the job-level result rewrite. A
reintroduced cancellation or silent result-rewriting surface therefore cannot
become checkpoint evidence while silently weakening every later range that
depends on complete verdicts. Transient network loss is
isolated from source verdicts rather than ignored: checkouts and artifact
uploads retry once, compile and test failures with SwiftPM dependency-fetch
outage signatures retry once, and validation-base fetches are bounded and
retried before an everything-dirty fallback is accepted. A genuine
resolution or compile failure either matches no outage signature or fails
the retry exactly as before.

`.github` and `GITHUB_MIRROR_ALLOW_LIST.txt` are not package source. The
workflow removes those paths from the
package input and, whenever a validation range includes them, adds the first
available smoke package in this order: `tessera-packages/tarwin/tarwin-image`,
`tessera-packages/tarwin/packaging`, `infrastructure/meshscale` or
`infrastructure/cairn-external`. Tarwin's host tools come first because their
local dependency closure stays inside the fully mirrored `tessera-packages`
tree; the infrastructure packages remain fallbacks and still exercise broader
external dependency resolution. If the checkout carries none of them,
detection deliberately treats every package as dirty. The injected smoke
package proves the infrastructure path only when it survives mirror-closure
filtering into both the Linux build/test matrix and the release-binary
matrix, so filtering that leaves it out fails detection and names the missing
matrices rather than passing green as no work. Package changes outside
`.github` keep their normal dirty closure alongside a smoke package, so a
range carrying both infrastructure and source validates both.

The open-source mirror publishes binary releases only through the manual
`.github/workflows/release.yml` workflow. The person running it supplies a
package path registered in `.github/scripts/detect_dirty.swift`'s
`releaseProducts` and a tag of the form
`<package>-<major>.<minor>[.patch]`. The plan refuses unknown or unmirrored
packages, malformed or conflicting tags, missing executable products and any
local dependency absent from the mirror checkout. The released commit itself
must be reachable from the mirror's mainline: a manual dispatch can run on
any ref, so without that check a tag could pin binaries built from code that
never landed on main, or that later vanishes with its branch, breaking the
rebuild-from-tag promise every release makes. Reachability is answered
through GitHub's comparison API rather than a deepened local checkout, a
commit carrying commits the mainline does not or one diverged from it is
refused, an answer the API cannot give fails closed, and the verdict is
re-checked after the build matrix because a rewritten mainline can unmoor a
commit that was reachable when the plan ran. Release-product
classification is total and fail-closed: every executable product a
registered package declares must either be registered for publication or
explicitly excluded as internal tooling, so a newly added user-facing tool
cannot drift out of the release contract unnoticed. Because the private
monorepo can resolve a dependency the public checkout would merely lack, the
plan also classifies every package in the release export closure against
`GITHUB_MIRROR_ALLOW_LIST.txt` and refuses any dependency the mirror does
not publish. An unmirrored dependency therefore cannot be compiled into a
public binary merely because it was resolvable where the release was
planned. The provenance boundary is stricter than path resolution. A remote
package dependency or remote binary target fetches bytes outside the tagged
export at build time. A computed local dependency or binary-target path
cannot be statically exported or checked against the mirror boundary; an
absolute or package-escaping binary-target path likewise is not carried
inside the package's exported tree. A system-library target or pkg-config
entry resolves against the build host, and an unsafe build flag can inject a
search path, library, linker object or toolchain detail the static export
cannot enumerate. Each refuses the plan before any builder starts. The only
accepted unsafe flags are the explicitly vetted input-free
`-enable-builtin-module`, used by Tarwin's kernel-oriented sources for the
compiler's builtin module, and `-O`, KwiftDB's deterministic optimisation
override in debug validation builds; a target using any other unsafe flag,
or an empty unsafe-flag list, is not release-exportable. Registered Tarwin
packages run their GitHub release validation suites on Linux before the
build matrix starts. Tarwin packaging registers its complete
`TarwinPackagingTests` target rather than enumerating suites, so every
publication, recovery-media, archive, metadata and mirror-discovery contract
remains release evidence as the target grows, as does the large-object
throughput benchmark. A validation filter names a whole test target or one
suite type, never an individual method, so a release runs a complete target
or suite rather than one convenient case, and planning resolves every
registered filter against the tagged checkout's declared test targets and
the suite types their sources declare: a filter naming no target or suite
fails the plan before any matrix starts, so a renamed or phantom filter
cannot be published past. Validation is evidence, not just a zero exit
status: a filter that matches no test, a skipped test or a known issue each
fail the validation, so release tooling is never published merely because it
compiled.

A release build never uses the workflow checkout's working tree or a
pre-existing build directory. Every release product is built release-mode
from scratch in two independent partial `git archive` exports of the tagged
commit, limited to the package and its local dependency closure. Before
either export is extracted, the automation inspects every committed object
in that closure and refuses symbolic links, submodules and other non-regular
objects: a link can reach runner state outside the export, and a submodule
does not carry its source bytes in the tagged commit. The two hashes must
match before the second export's binary is staged. Differing export paths
alone cannot catch output that embeds a machine detail constant
across both passes, so the two builds run in scrubbed environments under
deliberately different user-facing state: each pass builds through `env -i`
with only an explicit variable set, inheriting nothing from the runner, and
the passes differ in `USER`/`LOGNAME`, locale, timezone, home, temporary
directory and a `PATH` that gains an export-specific empty entry, so a tool
that embeds even the inherited search list cannot hash identically in both
passes. Identical homes, user names, locales or timezones in both passes —
or uncontrolled CI variables inherited by both — would let an embedded host
detail hash identically even though a rebuild elsewhere diverges.
Timestamp-aware tools receive the commit time through `SOURCE_DATE_EPOCH`,
so reproducibility means rebuilding the commit rather than freezing whenever
CI happened to run, and `ZERO_AR_DATE` asks archivers to omit their own
timestamps when a product links through an archive. The release job
aggregates the explicit result of every dependency: planning and validation
must succeed, a platform matrix may skip only when it planned no binaries, and
publication never runs after a failed, cancelled or unexpectedly skipped leg.
Each builder stages a name-bound SHA-256 sidecar beside the exact binary it
produced. The release job requires exactly one binary and one sidecar per
planned artifact after the artifact download, verifies each sidecar's shape,
name binding and hash before removing it from the publication set, validates
executable object format and machine architecture, publishes `checksums.txt`,
reconciles the uploaded asset set and downloads it back for a byte-for-byte
comparison. Checkouts, artifact uploads and downloads, read-only tag and
asset-state checks, and the publication mutations each retry once across a
transient network failure; partial downloads are discarded before retrying.
The verification scratch is emptied before the first download as well, so it
is evidence rather than a cache and stale bytes cannot stand in for what
GitHub serves now.
Publication is idempotent, so a response lost after GitHub applied a tag
creation, release creation or upload resumes through the applied state
rather than being hidden as a false release verdict. Before creating the
release the automation atomically creates or verifies the tag ref at the
planned commit through the Git refs API. A correct lightweight or annotated
tag is accepted, while a tag at any other commit is refused. The release is
created without assets; its target, prerelease state and hidden automation
marker are verified before the first upload, and the mutable tag ref is
re-read immediately before binaries upload so a moved tag cannot attach
them to foreign state. Resumption accepts only automation-shaped state:
the release is not a draft, it targets the same commit, it carries the
prerelease flag implied by the tag and its notes carry a valid automation
marker. When the tag was absent during planning that marker must belong to
this workflow run; a tag already pointing at the commit keeps the documented
same-commit resume path through an earlier automation run's marker.
Anything else is foreign release state and is refused rather than receiving
the assets. A semver-suffixed tag is created as a GitHub prerelease. A tag
already pointing at the same commit resumes publication; the same tag at
any other commit is a conflict. The workflow has no concurrency group,
because replacing a pending dispatch would discard an independent release
invocation before it started; same-tag races are refused by atomic tag-ref
creation plus the release-state and marker checks before and after the
build matrix.

The release workflow is also its own regression harness. Pushes and pull
requests touching `release.yml` or `.github/scripts/` run the release
automation's fixture regression suite without entering the publication path,
so a validator that stopped refusing bad input is caught where it lands
rather than at the next tag; the manual plan job reruns the same suite before
planning, because a release must never be published merely because the
workflow itself still parses. Only a manual dispatch can enter the release
path, write permission is confined to the final publication job while every
compile and test step runs read-only, and every job carries a bounded timeout
so one hung compile or upload cannot occupy a runner for the default hours.
Every dynamic value, including dispatch inputs, plan outputs and matrix
entries, reaches shell through the environment rather than interpolation, so
malformed release data is data to refuse, never script source.

Binaries are staged from SwiftPM's own `--show-bin-path`, never by searching
`.build`, so a stale or wrong-architecture artifact cannot be picked up; an
empty staging directory is an error, and because the artifact round trip does
not preserve executable bits every file is chmodded back before publishing.
Every staged binary is validated when it is built and again after that round
trip. Linux artifacts must carry the ELF `EXEC` type or the `DYN` type used
by position-independent executables for the promised machine; macOS artifacts
must carry an arm64 `MH_EXECUTE` Mach-O image. Fat and fat64 headers are
followed through their slice bounds to the arm64 slice itself, so a truncated
slice, an object file or a header that merely names arm64 cannot pass as a
release binary.

Reproducibility is enforced at the linker as well as at comparison time:
debug symbols carrying object paths are stripped at link time and macOS links
omit the otherwise random `LC_UUID`, so the two independent scratch exports
can differ only through a genuine nondeterminism defect rather than through
metadata nobody checked. Linux release binaries link the Swift standard
library statically. Their ELF dynamic dependencies are inspected on the
builder and again after the artifact round trip: no entry may name the
toolchain's Swift runtime, core libraries or test libraries, and no
dependency may be spelled as a non-portable path rather than a system
soname. macOS binaries are inspected on their builder, where `otool` is
available, and may dynamically reference only the operating system's own
`/usr/lib` and `/System/Library` objects. A downloaded tool therefore does
not require the build toolchain, a package manager installation or another
private runtime layout.

Tarwin packages carry no manifest version: the numeric version in their tag
must have a nonempty train section in
`tessera-packages/tarwin/TARWIN-CHANGES.md`, and the GitHub release cites that
section at the released commit. Other packages use their stored `RELEASE.md`
when one exists; otherwise the GitHub release uses generated notes.

SwiftPM has no version field, so Swift projects with their own versioned
release automation declare `let version: String = "…"` at the top of every
`Package.swift` in the project. That variable feeds those project-specific
workflows; it is not what the open-source mirror workflow uses to choose or
validate a tag. MeshScale is pre-1.0 at `0.1.0`; the open Swift libraries that
follow the repository release train remain at `26.10.4` until a release is
explicitly authorised. Projects published through their own mirrors keep their
own release automation. Changing any manifest version is an explicit release
action, never part of documentation rollover.

## Start a new release week

Release weeks run **Monday–Sunday, Europe/Paris**. The heading uses the
`YY.month.week-of-month` convention, with weeks capped at 4.

1. Preview the rollover from the monorepo root:

   ```bash
   python3 tools/start_release_week.py
   ```

2. When ready, create the new weekly Markdown drafts:

   ```bash
   python3 tools/start_release_week.py --apply
   ```

3. Replace template comments with completed work and remove empty sections.
   Check the notes, independently of CI manifest versions:

   ```bash
   python3 tools/start_release_week.py --check
   ```

Use `--date 2026-11-09` to preview the following week. The script leaves
already-current `RELEASE.md` files unchanged and refuses to write anything
when template checks fail. It never resets Cairn, touches source files,
updates package manifests, or publishes a release.

When a new Tessera package directory with `package.kira` is added, the script
will discover it automatically and create its `RELEASE.md` from the shared
template during the next week rollover. The `tessera` system integration
directory is also tracked even though it has no root `package.kira`.
