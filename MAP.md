# Map of Alight

What this mirror of the Alight monorepo holds. The monorepo lives in Cairn;
this mirror publishes the folders in `GITHUB_MIRROR_ALLOW_LIST.txt`.
Harmony, the Swift AI assistant, is open source as well but published in
its own repository, [alight-im/harmony](https://github.com/alight-im/harmony);
it is not part of this mirror.

The mirror is an export, not the canonical history. Cairn can force-replace
the branch when correcting or regenerating that export, so mirror commit
hashes and ancestry are ephemeral transport details rather than release
provenance. Validate a tagged release, a signed artifact or the tree at a
fetched head rather than treating an untagged mirror commit as durable
identification.

| Folder | Holds |
| --- | --- |
| [`apps/`](apps/MAP.md) | KCode (the KiOS Xcode) and Kira Live |
| [`infrastructure/`](infrastructure/MAP.md) | The Cairn client (`cairn-external`), including the CLI, workspace daemon, file-system mounts and the iPhone and iPad app, and MeshScale, the WireGuard mesh |
| [`kios/`](kios/MAP.md) | `KCompression`, Apple's Compression framework for Linux and Windows |
| [`kira-packages/`](kira-packages/MAP.md) | Kira libraries: UI, layout, rendering, the database, IPC, the AI SDK, the system packages, argument parsing, KiraCode and the skill bench |
| [`languages/`](languages/MAP.md) | The Kira Language Framework (KLF) and the languages hosted on it: Kira, KArc |
| [`swift-packages/`](swift-packages/MAP.md) | Swift libraries: the AI SDK, ModelBoard, ChatGPT subscriptions, AlightKeys, KwiftDB, Kten, Klist, KwiftLog, SwallowedErrorCheck |
| [`tessera-packages/`](tessera-packages/MAP.md) | Tessera OS itself, as packages: the Tarwin kernel, boot loader, architecture ports, drivers and conformance suite under `tarwin/`, and the Linux-based system build with its services, command-line tools and system apps |

Files at the top:

- `.github/workflows/`: the mirror's CI: `ci.yml` builds and tests the
  published Swift packages dirtied by a pull request's exact merge input or
  by a batched main validation range (`.github/scripts/detect_dirty.swift`
  walks the mirror's package graph) in the Linux matrix. Every default-branch
  push triggers a batch: mirror pushes are synthetic Cairn backports that can
  arrive seconds apart and are the one trigger GitHub reliably delivers on
  this mirror, while the hourly and weekly schedule entries remain redundant
  backstops rather than the chain's driver. A push to another branch keeps
  its event-local range rather than joining the default branch's checkpoint
  chain. Once a green checkpoint exists a batch diffs the newest reachable
  green push, scheduled or manual validation checkpoint on the same branch to
  the current head: a checkpoint is accepted only when GitHub's comparison
  API proves the tested head descends from it, and green runs left behind on
  rewritten mirror history are skipped. When the comparison instead proves
  the tested head is an ancestor of a newer green run's head, that newer
  endpoint validation is not evidence for the older tree: net diffs can hide
  content that later changed again or was reverted, so the scan continues to
  an older green checkpoint this head descends from and the late batch still
  validates its own range rather than passing as a no-op. No push is
  retired, coalesced or skipped because another queued or in-flight batch
  covers the same commits: overlapping synthetic mirror commits can produce
  overlapping validation ranges, but every pushed tree receives its own
  complete verdict even when that duplicates work a neighbouring run also
  performs. A failed batch is never a checkpoint, so its range remains
  inside the next delta.
  Before the first green checkpoint the chain restarts from the parent of
  the oldest push, scheduled or manual batch found in the bounded scan of
  GitHub's batch history, so a failed first batch remains inside every later
  range; only when no earlier batch is visible does a genuinely first batch
  bootstrap from the tested commit's parent. If that checkpoint scan cannot
  be completed, detection treats every package as dirty rather than risking
  an unvalidated gap. Pull-request validation
  diffs the checked-out merge commit against its first parent when the
  checkout really is a merge commit, so a base branch that advanced after
  the event cannot pull unrelated base changes into the range; a non-merge
  head checkout falls back to the event's recorded base. Pull requests are
  never checkpoints because their merge commits are ephemeral rather than
  durable mirror history. A cadence-driven full matrix is the whole-tree
  backstop for default-branch pushes and scheduled batches; the weekly cron
  entry is only an extra trigger because a run cannot tell which schedule
  entry started it. A manual dispatch defaults to the full matrix and can opt
  into the same checkpointed delta.
  Only a package whose transitive local dependency closure is present in the
  mirror enters the matrix; one outside the closure is omitted and reported
  in the run summary rather than failing later in SwiftPM resolution. The
  omission is a mirror boundary verdict only while the missing tree is one
  the mirror never published: detection classifies each absent dependency against
  `GITHUB_MIRROR_ALLOW_LIST.txt`, and a dependency missing under an
  allow-listed tree means the validation range deleted or renamed it, or the
  export itself is inconsistent, so detection fails the run and names the
  package and the missing dependency rather than letting the broken
  dependents pass green by omission. The allow list rather than the range
  diff is the oracle, so the verdict holds on every everything-dirty
  fallback, whatever its cause. One fallback is deliberate even when a diff
  exists: deleting or renaming any `Package.swift` removes the
  current-checkout graph node that would map the deletion back to its package
  and reverse-close over the dependents the removal may have broken, so
  detection treats every covered package as dirty rather than risking a green
  run that exercises none of them. Rename detection stays off in the
  validation diff itself: a cross-package move is a deletion plus an
  addition, so the package whose tree lost the file and its reverse
  dependency closure cannot go unbuilt. Object type changes stay in the
  diff as well, because replacing a source file or manifest with a symlink,
  submodule or another object type removes or changes a compile input rather
  than being no work. Matrix filtering itself fails closed:
  a missing detector output, a malformed entry, an unsupported Linux
  runner/architecture pair, a cache slug shared by two packages, a matrix
  package whose own manifest is absent, a release-product name outside the
  artifact and shell-word contract or duplicate Linux artifact names fail
  detection rather than becoming a no-work pass, cross-package cache
  contamination, an untested build or one binary overwriting another; a
  product set wider than the fixed upload fanout is chunked into another
  matrix row that fits the upload slots rather than refused, so no product
  is built with no artifact upload. Build and release-binary legs restore
  SwiftPM object caches split by purpose and keyed by architecture, a content
  fingerprint of the compiler, linker, Swift runtime modules, clang resources
  and system package inventory, and a fingerprint of the package's local
  dependency closure. The content fingerprint rather than the mutable `swift:`
  image tag is the toolchain input. Toolchain symlinks contribute their target
  text plus the content of a live readable target, so a dangling or looping
  link cannot break the probe merely by being dereferenced. If the probe still
  cannot prove the fingerprint, the leg compiles cold with caching disabled:
  the cache is an optimisation, never the revision's verdict. When the probe
  succeeds, an unchanged input reuses its newest generation without saving a
  duplicate; a changed input may seed from the newest generation for the same
  package and toolchain.
  When external dependency resolution is not pinned in the checkout, or a
  manifest interpolates a local dependency path the static graph cannot
  fingerprint,
  same-input reuse is disabled so an invisible input cannot hide in the cache.
  A restore that fails outright discards any partially extracted `.build`
  tree before compiling and forces a replacement generation after the clean
  rebuild even when the failed restore still reported a same-input matched
  key. Cache restore and save failures never decide the run's verdict, and
  a compile failure with incremental-cache corruption signatures is rebuilt
  once from a clean tree. Schedule-cadenced and explicit full matrices
  deliberately do not restore those incremental object trees: exact reuse
  can leave unchanged inputs uncompiled, so the environmental backstop would
  otherwise only
  relink and test what a previous environment compiled. Those cold builds
  still save their green trees for later incremental ranges. Every run is
  independent: no concurrency group
  retires a queued or in-flight validation, matrix fan-out bounds only how
  many legs run at once, and every job carries a bounded timeout. Detection
  enforces that uncancelled shape before choosing a validation base: a
  workflow or job concurrency key, a job without a bounded timeout, a matrix
  without an explicit `fail-fast: false`, a job-level `continue-on-error` or
  a `ci` aggregate that does not run unconditionally over detection and both
  matrix results fails the run. Step-level `continue-on-error` remains
  legitimate on retried environmental operations; the failure is the
  job-level result rewrite. Cancellation or silent result rewriting cannot
  re-enter while green checkpoint evidence continues to depend on complete
  verdicts. Transient network loss is
  isolated from source verdicts rather than ignored:
  checkouts and artifact uploads retry once, compile and test failures with
  SwiftPM dependency-fetch outage signatures retry once, and validation-base
  fetches are bounded and retried before an everything-dirty fallback is
  accepted. A genuine resolution or compile failure either matches no outage
  signature or fails the retry exactly as before. An explicit full manual
  dispatch has no validation base and therefore detects every package.
  Cadence-driven full validation is artifact-based rather than tied to the
  trigger that started a run: a green default-branch push or scheduled full
  run publishes a checkpoint artifact, and a later default-branch push or
  scheduled batch becomes full when that checkpoint is absent, untrusted,
  unreadable or older than the cadence slack unless a live one-day attempt
  lease is throttling a full-matrix retry. Both artifact lookups verify
  that the owning run belongs to this workflow on the same branch, and the
  checkpoint must come from completed success. The lease never becomes
  green evidence, and only push and scheduled runs publish the
  full-validation attempt or checkpoint artifacts, so a manual full
  dispatch cannot reset main's whole-tree clock. The full matrix gives
  environmental drift in otherwise undisturbed
  packages a verdict that belongs to no range wherever their dependency
  closure is mirrored.
  Runs upload the dirty registered release products' Linux binaries as
  Actions artifacts retained for 30 days. Products of one package and
  architecture share a grouped build job per upload-sized chunk and its
  incremental object tree, every chunk reusing the package's shared cache
  namespace, while upload still publishes one `<product>-linux-<arch>`
  artifact per product; an incremental run does not carry artifacts for packages it did
  not build. A validation range touching `.github` or
  `GITHUB_MIRROR_ALLOW_LIST.txt` uses the first available
  smoke package among `tarwin-image`, Tarwin packaging, MeshScale and Cairn.
  Tarwin's host tools come first because their local dependency closure stays
  inside the fully mirrored `tessera-packages` tree. The injected smoke
  package must survive closure filtering into both the Linux build/test and
  release-binary matrices; its omission fails detection as a mirror-contract
  failure rather than passing green as no work. When no smoke package exists,
  detection falls back to every package. `release.yml` makes a tagged binary
  release of one published package on demand, after registered validation,
  reproducible scratch builds in scrubbed, deliberately varied environments
  pinned to the commit's `SOURCE_DATE_EPOCH` and exact verification of
  builder digests, executable format, machine architecture, runtime
  dependency closure and assets pass. Planning
  resolves every validation filter to a test target or suite type the tagged
  checkout declares, so a renamed or phantom filter fails the plan before any
  build starts. Tarwin packaging registers its complete test target rather
  than a hand-maintained suite list, so every publication, recovery-media,
  archive, metadata and mirror-discovery contract remains release evidence
  as the target grows, as does the large-object throughput benchmark. Its
  plan refuses any local dependency in the release export closure that the
  allow list does not publish, even when a private monorepo checkout can
  resolve it, so unpublished code cannot be compiled into a public binary.
  Remote package dependencies and remote binary targets are refused outright
  because their
  bytes are not statically carried by the tagged export. Computed local
  dependency or binary-target paths, binary targets outside their package,
  system-library or pkg-config inputs and unvetted unsafe build flags are
  refused as well: they resolve against the build host or inject inputs the
  static export cannot enumerate. Only the vetted input-free unsafe flags
  `-enable-builtin-module` and `-O` are accepted. Release-product
  classification is total and fail-closed: every executable product a
  registered package declares must either be registered for publication or
  explicitly excluded as internal tooling, so a newly added user-facing tool
  cannot drift out of the release contract unnoticed. Before either
  reproducibility export is extracted, the
  automation inspects every committed object in that closure and refuses
  symbolic links, submodules and other non-regular objects: a link can reach
  runner state outside the export, and a submodule does not carry its source
  bytes in the tagged commit. Each builder stages a name-bound SHA-256
  sidecar beside its exact binary; the release job requires the exact
  binary-plus-sidecar transfer set after artifact download, verifies every
  digest's shape, name binding and hash, and removes the validated sidecars
  before publication so transfer corruption cannot be fingerprinted as if it
  were the build. Every dynamic value, including dispatch inputs, plan
  outputs and matrix entries, reaches shell through the environment rather
  than interpolation, so malformed release data cannot become shell source.
  Its checkouts, artifact transfers and idempotent publication step retry
  once across transient network loss without weakening the exact-tag and
  asset-set contract. The post-publication download starts in an emptied
  scratch directory, so stale bytes cannot stand in for what GitHub serves
  now. Publication atomically creates or verifies the tag
  ref at the planned commit before creating the release without assets,
  verifies the release target, prerelease state and automation marker
  before upload and re-verifies the mutable tag immediately before binaries
  upload. Publication resumes only into non-draft release state at the same
  target commit with the prerelease flag implied by the tag and a valid
  automation marker; semver-suffixed tags publish as GitHub prereleases,
  and no workflow concurrency group can replace a pending release dispatch.
- `AGENTS.md`: rules for every agent working here.
- `README.md`: what is here and how to build it.
- `RELEASES.md`: the release policy: CI publication gates, Tarwin train
  layout, macOS transport archives and attachable release disk images,
  pre-upload mirror staging and complete mirror release trees, metadata and
  discovery catalogs, served-mirror validation, package versions and
  release-note rotation.
- `GITHUB_MIRROR_ALLOW_LIST.txt`: what this mirror publishes.
