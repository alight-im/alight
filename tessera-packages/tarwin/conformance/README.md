# Tarwin 26.11.1 acceptance

This is a host-side Swift lab controller and evidence checker. It does not emulate a kernel, benchmark a Mac as if it were a reference machine, or turn unit tests into acceptance evidence.

`sh conformance/check-guest-entry.sh` separately runs the three-ISA QEMU protection and debug-guest boots, the implemented IRQ and timer checks, and Bochs VMX/EPT. It does not invoke the lab adapter or emit acceptance receipts.

```sh
swift test --package-path conformance --filter AcceptanceTests
swift test --package-path conformance --filter LimitsConformanceTests
swift run --package-path conformance tarwin-conformance refs.tsv /absolute/new-run /absolute/trusted-lab-adapter
swift run --package-path conformance tarwin-conformance refs.tsv /absolute/archived-run
swift run --package-path conformance tarwin-conformance --qemu dev.tsv /absolute/new-qemu-run /absolute/trusted-qemu-adapter
swift run --package-path conformance tarwin-conformance --qemu-suites qemu-suite-refs.tsv /absolute/new-suite-run /absolute/trusted-qemu-adapter
swift run --package-path conformance tarwin-conformance --qemu-suites qemu-suite-refs.tsv /absolute/archived-suite-run
swift run --package-path conformance tarwin-conformance --train refs.tsv /absolute/archived-run dev.tsv /absolute/qemu-run
```

The host-suite runner and shell validators share one compile discipline:
every Swift compile, SwiftPM build or test they start is machine-wide queue
work, while QEMU, debuggers and already-built witness executables remain
ordinary child processes. `conformance/swiftq.sh` provides
`tarwin_conformance_compile` for the standard compile pipeline: SwiftPM
build and test invocations plus direct assembler, compiler, linker and
object-tool invocations. Outside an existing admission it submits that work
as `swiftq run …` with the real harness toolchain named by the
`TARWIN_EMBEDDED_TOOLCHAIN_*` variables rather than a same-named queue shim,
whether the invocation names a standard tool on `PATH` or an absolute
toolchain path whose basename is that standard tool. A script already
admitted as one compile job runs the tool inside that admission instead of
nesting another queue wait. `swiftq` is found on `PATH`; `TARWIN_SWIFTQ`
names another queue command or executable. A validator or host-suite entry
without the queue has missing harness evidence and stops before compiling
rather than bypassing the machine-wide limit.

Use the train owner's inventory of **all** reference devices. Each non-comment row begins with eight tab-separated fields: `physical arch serial tarwin-build linux-build battery nested confidential`. Architectures: aarch64, x64, rv64. Append a ninth field, `vmx` or `svm`, for x64 only; an old x64 row with no identified backend cannot pass. Flags: yes/no from hardware discovery. Build identifiers name unique immutable builds; the Linux identifier must be the latest stable mainline configured per workload, not a distro version. The same serial must denote the same physical machine across reboots. Bind these identifiers to measured boot logs, approved reference inventory, compiler/options, workload versions and board configuration in the archived capture. The runner cannot authenticate a lab operator's claims.

In collection mode the output directory must not already exist. The runner starts the supplied executable once per reference **without a shell**, with argv: arch, serial, Tarwin build, Linux build, output root, plan path. Adapter standard output and error are captured in `<serial>.adapter.log` inside the evidence directory, never interleaved with the controller's machine-readable report; that diagnostic log is audit context rather than a passing measurement. The plan contains every required (key, system, trial) triple, tab-separated, including ten independent samples for each comparator. Next to it, `<serial>.definitions.tsv` carries the controller's exact machine-readable test definitions: every case key; every object type (including reserved-code rejection), generic right and signal; every train-matched syscall number and symbol with its valid-and-invalid-argument requirement, plus machine-readable coverage header and outcome rows for both populations; both relocation kinds with their architecture-exact outcomes; every diagnostic code with its required response; every §32 limit as decimal exact boundary, one-beyond rule and unit; the continuous coverage-guided fuzzing surfaces, mutation dimensions, required active-run/coverage/corpus/execution/counterexample evidence and failure vocabulary; and, in physical performance runs, every reference artifact name and exact feature population and every comparator, direction, unit, workload identity, minimum sample population and ten-trial rule. Budget thresholds are full positional decimal numerals and geometric-mean gates are scored exactly as tenth powers, never through binary floating-point rounding. The adapter must read those exact definitions rather than a copied table. The lab adapter owns machine reservation, boot, timeouts, workload execution, isolation of captures from guests and pinning the same compiler/options (including SPEC), corpus, units, configuration, and device serial. It must derive result bindings from its target, not echo requests. The controller records the entire inventory and a fresh collection ID. After a clean adapter exit, it seals the exact definitions plus SHA-256 hashes of every planned result and raw capture in a v6 receipt tied to that ID. It rechecks the inventory, exact definitions, every receipt and every captured byte before scoring. Dropping a reference, mixing runs, changing a definition, log or value, or replaying pre-v6 archives is not verified. Keep the complete directory read-only during scoring. These unkeyed receipts detect accidental changes; an operator able to replace the archive can also replace the receipts. Preserve it in trusted immutable lab storage. Receipt hashing is controller-owned streaming SHA-256 in the acceptance implementation itself: it preserves the canonical `hex *path` receipt rows without depending on `PATH`, a platform-specific digest executable or a digest tool's option dialect. Never supply a fixture or guest-controlled controller.

For each triple it writes `<root>/<serial>/<key>/<system>-<trial>.log` (original nonempty capture) and the sibling `.tsv` (one line, tabs):
```
26.11.1  physical|qemu|qemu-suite  arch  serial  key  system  build  trial  value  [unit]
```
Only a `tarwin` system row carries the inventory's Tarwin build identifier. Linux, io_uring, ext4, btrfs, KVM and bare-metal comparator rows carry the inventory's Linux build identifier; as below, the bare-metal CPU-bound comparator is the same nonvirtualized Linux workload running directly on the reference hardware.

For a suite case the row has exactly the first nine fields, value is pass/fail and trial is 1; pass means every assertion for that case executed on-target. For a §34.2 performance measurement the row has a tenth field naming the exact unit from the sealed budget definition; the checker rejects a missing or different unit before using the number. A continuous-fuzz pass additionally means the capture is a current health record of the always-on coverage-guided fuzzer for that exact architecture and build: active run identity, coverage and corpus totals, execution count and counterexample state are bound in the log, all definition-listed mutation dimensions are enabled, and no listed failure or unresolved counterexample is present. A fixed seed corpus, one-off smoke run, host-only fuzzer or fuzzer of a different build cannot pass. Benchmark values must be positive finite positional decimal numerals (never scientific notation, signs or grouping characters), unrounded and in consistent units: latency (microseconds, except probe nanoseconds), throughput/rate (operations, bytes, packets or builds per unit time), power (watts). For guest CPU-bound use equal work per time; for build benchmarks use builds per time, not elapsed time. For interactive/deadline use the measured percentile under load per trial. For power cycles the controller must capture at least 10,000 successful cycles per reference. Persist configuration and raw logs per comparator. Bare-metal CPU-bound comparison uses the nonvirtualized workload on the reference hardware (Linux build). Nested/confidential refusal gets tested even when the hardware lacks support.

Every performance `.log` begins with a strict `tarwin-performance-health<TAB>v4<TAB>26.11.1` prefix. Its rows bind collection, key, architecture, serial, machine logical processor population, measurement-core population, system, build, trial, execution identity, workload, workload version, canonical configuration digest, compiler, compiler-options digest, statistic, unit, sample count, independence, isolation and raw-evidence completeness, then `end<TAB>tarwin-performance-health`; those rows are positional and must appear in exactly that order, and nonempty raw workload output must follow. The statistic is exactly the definition's `measurement`, `p99-under-load`, `p999-under-load`, `measurement-under-load`, `one-flow-line-rate` or `exact-per-hit-difference-of-best-armed-and-unarmed-7x4096-hit-rounds` vocabulary. A positive decimal sample count at least the definition's minimum for the statistic, `independent<TAB>yes`, `interference<TAB>isolated` and `raw-evidence<TAB>complete` are required: at least 100 independent observations per trial for p99, at least 1,000 for p99.9, and at least seven repetition observations for the trivial-probe overhead statistic (each repetition times one 4,096-hit unarmed-control round and one 4,096-hit armed round, with the exact per-hit quotient of the best armed round total minus the best unarmed-control round total as the trial value). The trivial-probe measurement is exactly one measurement core because the budget is per hook hit, not a machine-wide or normalized multi-core experiment. Its raw figure rows carry the start and end clock value as well as the total of every round; the controller requires each total to equal its exact end-minus-start interval and replays the fourteen rounds as an alternating unarmed/armed chain (either side may be first), so a batch of every control round followed by every probe round is method failure rather than interleaved evidence. Figure rows begin at the first byte of their line as `name SPACE decimal LF` and every figure name occurs exactly once; a figure-shaped row with a missing value, a different delimiter or a repetition index outside the sealed one-through-seven shape, or a repeated figure name, is malformed machine evidence, not prose the controller may ignore. Workload identity, version, configuration digest and compiler binding must be identical for every system and trial of one budget on one reference, while every execution identity in that series must be unique so ten rows cannot be one copied or replayed run. Where §34.2 names the benchmark tool itself the workload is canonical rather than adapter-selected: fio rows use fio, network rows use iperf3 or netperf as applicable, SPEC rows use SPEC CPU 2017 and the corpus build uses SwiftPM. SPEC and the build benchmarks are compiler-bound: `-` toolchain fields, a changed compiler or changed options fail the gate even when the numbers pass. The machine population must exactly equal the logical CPU count sealed in the reference-ISA feature inventory, so a per-core rate or machine-width-sensitive measurement cannot be normalized against a second invented width. A missing, malformed, stale-collection, wrong-build or wrong-unit prefix is `NOT VERIFIED`; explicit shared interference, dependence, incomplete raw evidence, insufficient samples, a substituted canonical workload, a wrong statistic, inconsistent series inputs, a machine-population contradiction or a reused execution identity are `FAIL`.

The physical reference's three measurement-method artifacts are strict one-row-per-budget tables in the controller's canonical budget order, each bound by header rows to the collection, architecture and serial and closed by its own end row. `workload-versions.tsv` starts `tarwin-workload-versions<TAB>v1<TAB>26.11.1` and each budget row is `budget<TAB>key<TAB>workload<TAB>workload-version`; a workload §34.2 names cannot be substituted there either. `workload-configuration.tsv` starts `tarwin-workload-configuration<TAB>v1<TAB>26.11.1` and each row is `budget<TAB>key<TAB>configuration-digest<TAB>canonical-configuration-hex<TAB>configuration-utf8-hex`, where the digest is the same 64-lowercase-hexadecimal value the captures carry and is recomputed as the SHA-256 of the decoded payload, and the payload is the reviewable canonical configuration's UTF-8 bytes encoded as even-length lowercase hexadecimal. `compiler-options.txt` starts `tarwin-compiler-options<TAB>v1<TAB>26.11.1` and each row is `budget<TAB>key<TAB>compiler<TAB>compiler-options-digest<TAB>compiler-options-hex<TAB>options-utf8-hex`; compiler and payload are both `-` for a measurement with no toolchain, while SPEC and the build benchmarks must name a real compiler and a digest/payload pair whose digest is recomputed as the SHA-256 of the decoded options. Missing, malformed, incomplete, reordered or internally inconsistent artifacts are `NOT VERIFIED`. A capture whose workload, version, configuration digest, compiler or options digest disagrees with these sealed artifacts is a method `FAIL` even if it is internally consistent with the rest of its series.

`linux-comparator-build.tsv` is the separate comparator provenance artifact. It starts `tarwin-linux-comparator-evidence<TAB>v1<TAB>26.11.1`, is bound to the collection, architecture, serial and inventory Linux build identifier, and states a `mainline-stable` kernel series, canonical decimal kernel version, SHA-256 digest and lowercase-hexadecimal UTF-8 payload for the kernel configuration, and the same digest/payload pair for the compiler options. Distribution labels, release candidates, malformed versions, digest substitutions and missing reviewable bytes are not evidence. The offline checker cannot know which upstream release was newest on collection day; that currency judgment remains review, but the artifact makes the laboratory's claim exact and immutable.

`ReferenceEvidenceKit` gives a trusted Swift adapter one canonical implementation for this transcription-sensitive metadata. It emits the exact reference binding record, positive all-core reference-ISA artifact, typed platform capability artifact, canonical approved-inventory payload, physical form-factor capture prefix, three complete performance-method artifacts and Linux comparator artifact, recomputing payload digests and round-tripping machine-readable artifacts through the controller parser rather than asking the adapter to duplicate digest arithmetic or conditional validation. It also emits strict behavior-health, limit-health and performance-health capture prefixes and their companion single-record TSV rows, preserving adverse measurements and explicit behavior failures as valid `FAIL` evidence rather than correcting them into passes, and revalidates archived form-factor, behavior, limit and performance capture pairs with the controller parsers. For performance it additionally serializes measured trivial-probe repetition totals and their start/end clock evidence into the controller-checked raw figure artifact and preflights the complete ten-trial series through the controller's own cross-row inspection, separating missing archive structure from contradictory method evidence while preserving adverse measurements as valid FAIL evidence. Behavior serialization uses the catalog's own case-to-health metadata and required-case inventory conditionals; an incomplete behavior sequence remains missing evidence rather than a serializable result. The kit does not invent hardware facts: the adapter supplies only facts it measured, and a machine lacking a mandatory facility or platform minimum is not a reference machine. After writing artifacts, `swift run --package-path conformance tarwin-reference-preflight /absolute/archive <serial>` validates one machine against the exact rows in `collection.tsv` and prints stable `component<TAB>issue` diagnostics for malformed or missing machine-checkable evidence. Exit zero means the preflighted artifact population is internally valid; it is not acceptance, because sealing, scoring and laboratory review still belong to `tarwin-conformance`.

Every `<serial>.definitions.tsv` starts `tarwin-conformance-definitions<TAB>v8<TAB>26.11.1<TAB><collection-id>`; the collection ID is the uppercase UUID in `collection.tsv`. It is both a freshness challenge and part of the sealed input. Physical collections also carry `<serial>/reference/evidence.tsv`, an exact `tarwin-reference-evidence<TAB>v1<TAB>26.11.1` record binding the collection, architecture, serial and Tarwin/Linux build identifiers to nine canonical artifact roles: approved inventory, measured boot log, board configuration, reference-ISA feature inventory, platform capabilities, workload versions, workload configuration, compiler options and Linux comparator build. The record also binds the exact TVISA target for the architecture (`aarch64.base`, `x64.v3` or `rv64.base`). The artifacts live beside the record as `approved-inventory.tsv`, `measured-boot.log`, `board-configuration.bin`, `reference-isa-features.tsv`, `platform-capabilities.tsv`, `workload-versions.tsv`, `workload-configuration.tsv`, `compiler-options.txt` and `linux-comparator-build.tsv`; each must be a nonempty regular file, never a link, and is SHA-256-sealed into the same receipt as every result. The controller proves presence, exact binding and immutability, not the truth of the operator's claims: review of those bytes remains part of acceptance. `approved-inventory.tsv`, `reference-isa-features.tsv`, `platform-capabilities.tsv` and the three performance-method artifacts are not opaque, however. The approved-inventory artifact is byte-for-byte the complete `collection.tsv` manifest: a subset, reordering, whitespace mutation or per-machine variant is malformed rather than an equivalent inventory. `platform-capabilities.tsv` is an exact `tarwin-platform-capabilities<TAB>v1<TAB>26.11.1` artifact bound to collection, architecture and serial. It records the firmware family, exact firmware/table versions, secure or verified boot, machine-description table, IOMMU kind and all-DMA-capable coverage, root of trust with monotonic counters and sealed storage, memory bytes, storage kind/version/capacity and hardware random source. UEFI evidence must be at least 2.9 with secure boot and ACPI at least 6.4; SoC evidence must instead pair verified boot with devicetree at least 0.4. Memory may not be below 8 GiB or above the §32 physical-memory limit; after the separately captured form factor is known, phones/tablets require at least 8 GiB and every other role at least 16 GiB. Storage is NVMe at least 1.4 or UFS at least 4.0 with at least 256 GB. The feature inventory is an exact `tarwin-reference-isa-features<TAB>v2<TAB>26.11.1` inventory bound to the same collection, architecture and TVISA target. It states the machine's positive logical CPU population, bounded by the §32 CPU maximum, and carries one `feature<TAB>name<TAB>present<TAB>observed-cpus<TAB>logical-cpus` row for every facility §5.1 names explicitly beyond the TVISA target identity, with no missing or extra row. Because §5.1 counts a mandatory feature only when every core has it, both population fields must equal the logical CPU count; a partial population is not evidence. x64 evidence also binds the inventory's exact `vmx` or `svm` backend and uses that backend's virtualization facility set, never a mixture. Missing or changed feature evidence cannot be replaced by prose in a boot log. Missing, malformed, stale or substituted reference evidence is missing evidence and blocks collection and scoring. The physical definition rows spell this binding exactly: `reference-artifact<TAB>role<TAB>file<TAB>regular-nonempty<TAB>67108864` for every canonical artifact; `reference-isa-backend<TAB>vmx` or `reference-isa-backend<TAB>svm` on x64; `reference-isa-cpus<TAB>logical-cpus<TAB>decimal-positive<TAB>maximum<TAB>4096`, and one `reference-isa-feature<TAB>name<TAB>present<TAB>all-cores` row for every required feature in backend order. `reference-platform-format` and two `reference-platform-requirement` rows bind the platform artifact's exact row order and §5.2 firmware/IOMMU/root/memory/storage/random vocabulary. Three `performance-method-artifact` rows bind the three method files to their exact v1 table names, collection/architecture/serial header binding, canonical budget population and row/digest payload vocabulary. Every performance definition row is `performance-evidence<TAB>key<TAB>tarwin-performance-health<TAB>v4<TAB>unique-execution-required<TAB>machine-processors-cross-bound<TAB>measurement-cores-required<TAB>measurement-cores-consistent<TAB>positive-positional-decimal<TAB>geometric-mean-exact-tenth-power<TAB>maximum-measurement-bytes-N<TAB>maximum-result-row-bytes-N<TAB>statistic<TAB>compiler-binding<TAB>workload<TAB>minimum-samples-N`, followed by the exact conditional network-width, measurement-core or probe raw-evidence vocabulary of its budget; `workload` is the canonical tool for externally named benchmarks or `adapter-selected-workload` for harness measurements. The probe overhead row binds the exact `exact-per-hit-difference-of-best-armed-and-unarmed-7x4096-hit-rounds` statistic, a sample population of exactly the seven repetitions that statistic shape contains, one exact measurement core, machine-checked raw repetition totals and exact figure-row/interleaving-timestamp evidence rather than leaving mean, median, one-run, batched or machine-width-normalized probe measurements interchangeable. For that budget the raw workload output following the performance-health terminator is textual target figure evidence: `rounds 4096`, `repetitions 7`, one nonzero `verified-worst-case-instructions` row, exactly one positive `unarmed-repetition-<n>-total-nanoseconds` and one positive `armed-repetition-<n>-total-nanoseconds` row for every n from 1 through 7, each bracketed by exactly one `start-nanoseconds` and one `end-nanoseconds` clock row whose exact end-minus-start difference is that total, plus consistent best-total, per-hit and `hit-overhead-nanoseconds` rows. The fourteen rounds must form one alternating unarmed/armed chain in either unarmed-first or armed-first order; a batch of every control round followed by every probe round is not interleaving. The best rows must be the minima of their repetition populations, the per-hit rows and `hit-overhead-nanoseconds` the exact integer floors those totals imply, and the scored positional decimal measurement must equal the exact quotient of the best armed total minus the best unarmed-control total divided by 4,096, without integer or floating-point rounding. Figure rows begin at the first byte of their line as `name SPACE decimal LF` and every figure name occurs exactly once; missing, duplicated, malformed or inconsistent rows are method failure even when the health prefix claims seven complete samples. Repetition-indexed rows outside the sealed one-through-seven shape are not additional evidence: an eighth repetition, a zeroth repetition or a malformed index means the target ran a different experiment, so the capture is method failure rather than a superset of the statistic. The nonzero verified worst-case instruction figure is the target's own evidence of which signed probe image was measured, and one collection measures one image: the figure must be consistent across the ten-trial series, because a divergence either switched the probe mid-series or transcribed the figures, and no laboratory explanation reconciles either with one unchanged experiment. A continuous-fuzz `.log` must begin with this machine-readable health prefix (exactly one mutation row for every dimension named in the definitions and no other dimension), after which the raw fuzzer transcript may follow:
```
tarwin-fuzz-health	v1	26.11.1
collection	<collection-id>
key	syscall.continuous-fuzz|ring.continuous-fuzz
arch	<aarch64|x64|rv64>
build	<tarwin-build>
run	<fuzzer-run-id>
method	coverage-guided
surface	<definition-surface>
inputs	valid-and-invalid
mutation	<dimension>	enabled
coverage-edges	<positive decimal integer>
corpus-entries	<positive decimal integer>
executions	<positive decimal integer>
counterexamples	0
failures	none
active	true
end	tarwin-fuzz-health
```
The checker requires exact key, collection, architecture and build binding, a safe active-run identifier, exactly the listed mutation population with every mutation enabled, positive counters, zero counterexamples, the exact failure vocabulary (`none` or a nonrepeated comma-separated subset of the definition-listed failures) and the terminator. Unknown or duplicated header fields, a missing or extra mutation, malformed failure punctuation, a non-fuzz prose log or a pass value without this prefix is `NOT VERIFIED`; explicit inactivity, a disabled mutation, any counterexample or any listed failure is `FAIL` even when the result row says `pass`.

The object population case uses the same strict prefix shape with header `tarwin-object-coverage<TAB>v1<TAB>26.11.1`, exactly one row for every controller-defined object type (`object-type<TAB>code<TAB>defined-pass` or `reserved-rejected`), right (`object-right<TAB>bit<TAB>enforced`) and signal (`object-signal<TAB>bit<TAB>observed`), then `end<TAB>tarwin-object-coverage`. The syscall index cases use header `tarwin-syscall-coverage<TAB>v1<TAB>26.11.1` and exactly one `call<TAB>number<TAB>symbol<TAB>valid-executed` row in `syscall.valid-index`, or exactly one `call<TAB>number<TAB>symbol<TAB>invalid-rejected` row in `syscall.invalid-index`, for every train-numbered call before `end<TAB>tarwin-syscall-coverage`. Rows may not be duplicated, omitted, added outside the sealed population, or carry another symbol. Missing or malformed coverage is `NOT VERIFIED`; a complete capture with an explicit wrong outcome is `FAIL` even when the result row says `pass`.

The `loader.relocations` case uses header `tarwin-loader-relocation-coverage<TAB>v1<TAB>26.11.1` and exactly one `loader-relocation<TAB>kind<TAB>outcome` row for each of the two §7.3 relocation kinds before `end<TAB>tarwin-loader-relocation-coverage`. Both rows require a nonempty table. The relative outcome is `nonempty-relr-decoded-image-base-added`. The authenticated-relative outcome is `nonempty-type-tag-validated-image-base-added-storage-signed` on aarch64 and `nonempty-type-tag-validated-image-base-added` on x64 and rv64. The definitions archive carries the architecture-exact rows; an empty-table proof, a missing or extra kind, malformed structure, an unsigned aarch64 authenticated relocation or another wrong outcome cannot pass.

Each signed-image loader case (`loader.image-integrity`, `loader.page-integrity`, `loader.expiry-revocation`, `loader.train-target` and `loader.trust-state`) uses the behavior outcome vocabulary in a `tarwin-loader-health<TAB>v1<TAB>26.11.1` prefix: the common binding rows, exactly one `loader-behavior<TAB>behavior<TAB>outcome` row naming the case's behavior, `end<TAB>tarwin-loader-health`, then the raw observations. The row certifies completion of the case's finite observation sequence. A `completed-failed` or `failed-incomplete` row is `FAIL`; `incomplete`, a missing or duplicate row, another behavior or malformed structure is `NOT VERIFIED`.

Every `diagnostic.TARWIN-*` case uses header `tarwin-diagnostic-health<TAB>v1<TAB>26.11.1` and exactly one `diagnostic<TAB>code<TAB>response` row before `end<TAB>tarwin-diagnostic-health`. The code must be the case's own code and the response must be the exact §35 response sealed in the definitions archive: `build-error`, `terminate-process`, `refuse-operation`, `jetsam-process`, `reject-boot-set`, `fall-back-to-other-slot`, `refuse-boot`, `refuse-device-grant`, `restart-driver`, `report-feature-unavailable` or `panic-kernel`. For the three build-error codes the adapter archives the exact target cross-compile refusal. A missing/extra row, another code or malformed structure is `NOT VERIFIED`; the required code with a wrong observed response is `FAIL`.

The `power.10000-cycles` `.log` likewise begins with a strict `tarwin-power-cycles<TAB>v1<TAB>26.11.1` prefix containing `collection`, `key`, `arch`, `build`, `successful-cycles`, `failed-cycles` and `end<TAB>tarwin-power-cycles`; raw suspend/resume output follows. At least 10,000 successful cycles and zero failed cycles are required. A shortfall or failure is `FAIL`; a missing, malformed, stale-collection or prose-only capture is `NOT VERIFIED`.

The `boot.ab-fallback` `.log` begins with `tarwin-boot-ab-fallback-health<TAB>v1<TAB>26.11.1`, the common collection/key/architecture/build binding rows, exactly one `boot-ab-fallback<TAB>behavior<TAB>outcome` row for each sealed behavior (`fallback-countdown-and-confirmation`, `exhaustion-recovery-and-refusal-charge`, `power-loss-write-atomicity` and `damage-rejection`), and `end<TAB>tarwin-boot-ab-fallback-health`; the raw observations follow. Every behavior must report `completed-passed`. A `completed-failed` or `failed-incomplete` behavior is `FAIL`; `incomplete`, a missing or duplicate row, an unknown behavior or malformed structure is `NOT VERIFIED`.

Each other Boot-and-update case uses the behavior outcome vocabulary in a `tarwin-boot-update-health<TAB>v1<TAB>26.11.1` prefix: the common binding rows, exactly one `boot-update-behavior<TAB>behavior<TAB>outcome` row for the case's sealed behavior (`rollback-protection`, `recovery`, `soft-reboot` or `live-update`), `end<TAB>tarwin-boot-update-health`, then the raw observations. The row certifies completion of the case's finite observation sequence. A `completed-failed` or `failed-incomplete` row is `FAIL`; `incomplete`, a missing or duplicate row, another behavior or malformed structure is `NOT VERIFIED`.

Each Allocator case uses the same outcome vocabulary in a `tarwin-allocator-health<TAB>v1<TAB>26.11.1` prefix: the common binding rows, exactly one `allocator-behavior<TAB>behavior<TAB>outcome` row for the case's sealed behavior (`type-isolation`, `zero-tag-quarantine` or `failure`), `end<TAB>tarwin-allocator-health`, then the raw observations. The row also certifies completion of the case's finite observation sequence, so an early exit after a failure is `failed-incomplete` (`FAIL`) while `incomplete`, a missing or duplicate row, another behavior or malformed structure is `NOT VERIFIED`.

Each Memory case uses the same outcome vocabulary in a `tarwin-memory-health<TAB>v1<TAB>26.11.1` prefix: the common binding rows, exactly one `memory-behavior<TAB>behavior<TAB>outcome` row for the case's sealed behavior (`copy-on-write`, `file-mappings`, `compression-swap`, `purge-jetsam`, `large-pages`, `tags` or `shared-virtual-addressing`), `end<TAB>tarwin-memory-health`, then the raw object-level and fault-entry observations. The behavior row certifies completion of both finite observation sequences. A `completed-failed` or `failed-incomplete` row is `FAIL`; `incomplete`, a missing or duplicate row, another behavior or malformed structure is `NOT VERIFIED`.

Each Storage case uses the same outcome vocabulary in a `tarwin-storage-health<TAB>v1<TAB>26.11.1` prefix: the common binding rows, exactly one `storage-behavior<TAB>behavior<TAB>outcome` row for the case's sealed behavior, `end<TAB>tarwin-storage-health`, then the raw observations. The population covers the canonical TRFS format reference, crash consistency, encryption, I/O QoS, native-storage inventory/refusal and every enrolled transport witness. Native-transport behavior names are the stable suffix of the case key with `.` written as `-`. The row certifies completion of the case's finite observation sequence. A `completed-failed` or `failed-incomplete` row is `FAIL`; `incomplete`, a missing or duplicate row, another behavior or malformed structure is `NOT VERIFIED`.

Each native Security case uses the same outcome vocabulary in a `tarwin-security-health<TAB>v1<TAB>26.11.1` prefix: the common binding rows, exactly one `security-behavior<TAB>behavior<TAB>outcome` row for the case's sealed behavior, `end<TAB>tarwin-security-health`, then the raw observations. The exploit-mitigation rows name return-oriented and jump-oriented attacks, code-pointer substitution, shadow-stack violation, user-memory access from the kernel, page-table tampering through the gated writer and per-CPU-model speculative execution exactly as §34.1 does; the remaining security rows name their catalogued admission, measurement, attestation or key-isolation behavior. A `completed-failed` or `failed-incomplete` row is `FAIL`; `incomplete`, a missing or duplicate row, another behavior or malformed structure is `NOT VERIFIED`.

Each native Time case uses the same outcome vocabulary in a `tarwin-time-health<TAB>v1<TAB>26.11.1` prefix: the common binding rows, exactly one `time-behavior<TAB>behavior<TAB>outcome` row for the case's sealed behavior (`clock-page` or `timer-deadlines`), `end<TAB>tarwin-time-health`, then the raw observations. The row certifies completion of the case's finite observation sequence. A `completed-failed` or `failed-incomplete` row is `FAIL`; `incomplete`, a missing or duplicate row, another behavior or malformed structure is `NOT VERIFIED`.

Hard latency maxima are not geometric-mean budgets: averaging trials must not hide one violation. The `sched.preemption-critical-section` `.log` therefore begins with `tarwin-trace-bound-health<TAB>v1<TAB>26.11.1` and exactly one row each for `collection`, `key`, `arch`, `build`, `measurement`, `unit`, `bound`, `samples`, `worst` and `violations`, then `end<TAB>tarwin-trace-bound-health` and the raw trace. The measurement, unit and decimal bound must exactly match the sealed `trace-bound` definition (`preemption-disabled-critical-section-maximum`, `microseconds`, `20` for §12.9); samples must be positive. The worst value is an exact nonnegative positional decimal, never scientific notation or a rounded binary floating-point spelling, and is compared digit-for-digit with the bound. A worst value above the bound or any violation is `FAIL` even when the result row says `pass`. Missing, malformed, stale-collection, wrong-unit or prose-only evidence is `NOT VERIFIED`.

The other §34.1 functional cases use the same strict completion vocabulary under suite-specific prefixes. Objects-and-IPC uses `tarwin-object-ipc-health` and rows `object-ipc-behavior<TAB>behavior<TAB>outcome`; Scheduling uses `tarwin-scheduling-health` and `scheduling-behavior`; Security uses `tarwin-security-health` and `security-behavior`; platform composition uses `tarwin-platform-health` and `platform-behavior`; train integrity uses `tarwin-train-health` and `train-behavior`; observability uses `tarwin-trace-health` and `trace-behavior`; Devices uses `tarwin-device-health` and `device-behavior`; GPU uses `tarwin-gpu-health` and `gpu-behavior`; Network uses `tarwin-network-health` and `network-behavior`; Hypervisor uses `tarwin-hypervisor-health` and `hypervisor-behavior`; Power cases other than the cycle counter use `tarwin-power-health` and `power-behavior`; Probes use `tarwin-probe-health` and `probe-behavior`; virtual machines use `tarwin-tvmm-health` and `tvmm-behavior`; Android integration uses `tarwin-android-health` and `android-behavior`. Each prefix has the common collection/key/architecture/build binding rows, exactly one row for the case's sealed behavior, `end<TAB>` plus the prefix name, then raw observations. The behavior names are sealed in `<serial>.definitions.tsv`; for the platform-composition, train-integrity, observability, hypervisor, virtual-machine and Android-integration cases they are the stable suffix of the case key with `.` written as `-`. As in the other behavior suites, `completed-failed` and `failed-incomplete` are `FAIL`, while `incomplete`, a missing or duplicated row, another behavior or malformed structure is `NOT VERIFIED`.

Every machine-readable terminator above is an exact line terminated by LF. A suffix, missing newline or terminator embedded in trailing raw output does not terminate the header.

The checker compares per-workload geometric means, not an average across devices or workloads. The metadata comparator is the better of separately measured ext4 and btrfs for **each** operation. Missing data, unsupported ISAs, a different serial/build, a failed case, or any missed gate blocks the train. Exit: 0 = catalogued gates passed, 1 = blocked, 2 = invocation/inventory error. A green report still requires review of captures and the coverage ledger; it is not a certificate of full spec conformance.

### Port-ring continuous fuzzer

`ring-fuzz` is the conformance-owned coverage-guided port-ring protocol fuzzer. It drives the production `RingEndpoint` and `PortSubmissions` code with hostile shared-memory headers, valid and invalid ring geometries, monotonic-cursor corruption, varied operation records and completion-capacity backpressure. Its four mutation populations are exactly the sealed `ring.continuous-fuzz` dimensions, and its health output uses the strict prefix above:

```sh
swift run --package-path conformance ring-fuzz --seed 1 --iterations 10000 \
  --collection <collection-uuid> --arch x64 --build <tarwin-build> --run <fuzzer-run-id> \
  --health <root>/<serial>/ring.continuous-fuzz/tarwin-1.log
swift run --package-path conformance ring-fuzz --replay <256 hex digits>
```

`--continuous` rewrites the health and bounded corpus snapshot while remaining active. A host run is development evidence only. Acceptance requires the same evaluator, or a guest composition equivalent to it, executing continuously inside the measured aarch64, x64 and rv64 kernel build; a host-only fuzzer cannot satisfy `ring.continuous-fuzz`.

### Hosted subsystem suite wiring

`tarwin-host-suites` is the development runner for the subsystem tests already present in this tree:

```sh
swift run --package-path conformance tarwin-host-suites --list
swift run --package-path conformance tarwin-host-suites /path/to/tarwin /new/output-dir --suite memory
swift run --package-path conformance tarwin-host-suites /path/to/tarwin /new/output-dir --entry probes.core
swift run --package-path conformance tarwin-host-suites /path/to/tarwin /new/output-dir --all
```

The `harness` suite is part of the same selection and of `--all`. Its entries
run the conformance controller, host-suite registry, guest-evidence scoring,
process-control, QEMU-matrix and QEMU-suite adapter test targets. Those tests
protect the evidence machinery itself, so they deliberately carry no related
acceptance-catalog keys: a harness pass is not subsystem or on-target evidence,
and inventing traceability for it would misrepresent what passed.

`--list` emits the machine-readable wiring: suite, entry, execution kind (`swift-test` or `script`), package or script area, SwiftPM filter or script name, related acceptance-catalog keys and host requirements. Entry identifiers are capability names, so a duplicate registration is corrupt wiring: `--list` still prints the registrations for diagnosis, but every execution selection is an invocation error before either registrant can run or be silently shadowed. The runner executes entries sequentially, never in parallel, through `nice -n 10`. Registered package and script paths are checked component by component with exact case after lexically resolving `.` and `..`, so a case-insensitive macOS volume cannot hide wiring that is broken on case-sensitive validation systems. Swift entries run as `swift test -j 2 --filter <target>` in each owning package's normal SwiftPM build directory; script entries run the checked-in integration diagnostics, the three-target freestanding compile gate and every package's on-target probe (`probe.*`, each `tests/*/run.sh` and each `run.sh` in a probe directory) through the shell its first line names (`sh` or `bash`), found on `PATH`. A script that refuses to run without a first argument is given an empty work directory under the output directory. Compile and boot scratch is removed after the run, but first every evidence file the entry declares is copied into `<entry>.evidence`; the section 6 entries use this for their `section6-validation.tsv` row reports and the bootless boundary checks for their `composition-validation.tsv` and `w0-validation.tsv` verdict rows. A passing script whose declared evidence is absent or cannot be copied is `not-verified`, never a pass. Each child is in its own process group, so a timeout terminates SwiftPM, compiler, shell, emulator and test descendants together. It treats a missing package, script, tool, host requirement, matching test, skipped test, test run with a known issue, silent script or filter, an environment variable a script requires (`${NAME:?…}`, reported before the script starts when every run needs it and from the shell's refusal when only a branch does) but the host has not set, a probe that skips itself (exit 77) and a script that exits zero after printing the whole-probe boundary `<probe>: NOT RUN` (the rv64 probes' report of an emulator without the extension under test) or after explicitly declining positive execution evidence (the x64 feature-detection probes' bounded absence path) as `not-verified`; a zero-test filter can never pass. The whole-probe boundary is exactly the label after the colon, matching the root gate: a later `NOT RUN` clause in a line that first reports positive evidence is partial optional-equipment absence and does not erase the evidence the probe produced. Metal entries require a runtime Metal device, not just a macOS SDK, and QEMU integration entries require all three system emulators. `host-suites.tsv` records execution kind, status, reason, exit code, duration, log path, requirements and traceability keys. `TARWIN_HOST_SUITE_TIMEOUT_SECONDS` changes the 30-minute per-entry timeout.

On macOS the `integration.tarwind-kernel` entry runs the production hosted
kernel's whole `TarwindKernelTests` target in the sibling
`tessera/build/tarwin-hosted` package, resolved relative to the Tarwin root.
That is direct user-mode kernel evidence distinct from
`integration.tarwind-hosted`, which runs the conformance composition checks.

`integration.hosted-kernel-conformance` is the bounded core end-to-end
evidence path for the sibling `tarwin-arch-hosted/conformance` driver. It
builds the real `tarwin-hosted-conformance` executable through the compile
queue, boots fifty-six fresh hosted kernel compositions across objects/IPC,
syscall dispatch and user-copy isolation, the implemented scheduling cases,
the time cases, the complete memory, allocator, loader and security behavior
populations, the whole boot-and-update behavior set and the exact CPU limit,
then validates the strict `tarwin-hosted-conformance` index and one
`tarwin-hosted-case` capture per key. The host-suite runner publishes that
index and every capture from the entry work directory. The supplemental
`hosted.syscall.*` cases are deliberately absent from acceptance traceability;
all of these rows are hosted development evidence and can never satisfy the
three-ISA acceptance requirement.

`integration.hosted-kernel-extended-conformance` reuses the same strict
execution and envelope validator for the remaining implemented
acceptance-catalog hosted population: device DMA, interrupt, restart and
hot-plug behavior, the power cases, probe verifier and hook behavior,
nineteen exact limits beyond the core CPU limit, and the implemented trace
ring, monotonicity, counter-ownership, callchain and panic-warm-reset cases.
It is a separate entry because exact million-entry populations and broad
device/power/trace evidence are deliberately more expensive than the bounded
core gate; separating the populations keeps a core failure report quick
without allowing the extended implemented registry to become untested dead
code. Both entries share
`conformance/hosted-kernel-conformance-common.sh`, so the index, binding,
capture-shape and pass-row rules cannot drift apart.

The hosted user-mode ABI lane is part of the same registry rather than only
the platform gate: `syscall.libtessera-native-backend`,
`ipc.libtessera-port-rings`, `syscall.libtessera-random-backend` and
`loader.libtessera-hosted-image` run the sibling LibTessera backend's native
call transport, port-ring waiting, seeded random fast path and hosted image
trap rewrite tests. They exercise the production client and launch-boundary
code on the host; they do not claim a verified guest application execution.

`probe.panic.live-recovery` runs the freestanding recovery program under QEMU
on aarch64, x64 and rv64 and drives it with the real recovery tool over each
machine's serial line: status, diagnostic export, repair, train restoration,
credentialed erase, reinstallation and restart. Its result is recovery-boot
development evidence, not proof that a signed production recovery image has
been found on storage.

The `scale` suite selects `scale.massive`, the sustained-population ScaleConformanceTests target; it is part of `--all` like every other registered entry. These passes are development evidence only. SwiftPM entries do not execute a kernel on aarch64, x64 or rv64; QEMU script entries execute only their freestanding diagnostics, not a signed production kernel. Neither satisfies `--qemu-suites` or becomes §34 acceptance or §34.2 performance evidence. Acceptance still requires the on-target adapters and archives above.

### Three-ISA QEMU functional suites

`--qemu-suites` is the machine-readable harness for the full §34.1 functional
catalog on QEMU. Its inventory rows declare the optional nested and
confidential-virtualization facilities exposed by that emulator configuration
(the first `yes|no` is nested, the second confidential); an x64 row appends the
CPU model's virtualization backend exactly as a physical row does:

```
qemu-suite  aarch64|rv64  serial  tarwin-build  yes|no  yes|no
qemu-suite  x64             serial  tarwin-build  yes|no  yes|no  vmx|svm
```

The adapter must validate that the machine actually has the declared facilities;
an incorrect declaration cannot select the easier conditional case. An x64 row
without its backend is invalid: VMX and SVM are mutually exclusive CPU models,
so one unidentified row cannot truthfully complete both architectural suites.
Enroll separate emulator machines when both x64 models, or both presence and
absence of an optional facility, are in scope. An inventory must cover all
three architectures. The controller plans one Tarwin trial for every functional
suite case, chooses the execution or refusal form of each conditional
virtualization test from the declared machine, emits the exact §32 decimal
limit definitions, seals them into the same v6 receipt format and blocks the
train on any missing or failed case. Because the inventory has no battery,
native-storage or machine-role discovery, it has no form-factor case, no
native-storage inventory or transport cases, no W10 reference-class check and
no §34.2 comparator trials. QEMU results are real
emulator evidence only: they never become physical acceptance, W0/W1 milestone
evidence, or a performance-gate result. `--qemu` remains the separate
aarch64-only W0/W1 milestone archive.

### Conformance guest

[`guest/`](guest/README.md) builds `<build>.<arch>.elf`, the image the executor
below boots, for aarch64, x64 and rv64. It implements the guest contract and
runs on-target cases against the kernel packages; today those are the §32
limit cases, eight cases of the Objects and IPC suite (the object
population, handle lifetime, channel, port, ring, synchronous call,
cancellation and peer death) and eight cases of the
Scheduling suite (fairness, precedence and starvation bounds, deadline
admission and budgets, inheritance and donation, work intervals,
heterogeneous placement, kernel floating-point brackets and lazy
extended-vector state) and two native Time cases (the published clock page and
architectural timer delivery), the three Allocator cases, the seven Memory
cases, the Probes cases (verifier positive and negative, hook semantics,
map and ring behavior, helper isolation, measured native-probe overhead
and the eight hook types), the six Loader and code signing cases, the four
implemented Security cases (capability-only admission, CPU admission,
per-model speculative mitigation admission and key isolation), six
Trace cases and `boot.ab-fallback` of the Boot and update suite (`sh
conformance/check-boot-guest.sh`: the §6.5 slot selection, confirmation,
arming and refusal charge over a protected variable in guest memory that
loses power at every write; no boot set is entered). `sh
conformance/check-limits-guest.sh`, `sh
conformance/check-objects-ipc-guest.sh`, `sh
conformance/check-scheduling-guest.sh`, `sh
conformance/check-allocator-guest.sh`, `sh
conformance/check-memory-guest.sh`, `sh
conformance/check-probes-guest.sh`, `sh
conformance/check-loader-guest.sh`, `sh
conformance/check-security-guest.sh`, `sh
conformance/check-trace-guest.sh` and `sh
conformance/check-storage-suite-guest.sh` build it, boot it on all three QEMU machines and score every capture with the
adapter's parser and the controller's checker for each key. The cases drive
the kernel packages on the machine directly; no kernel image with a
system-call boundary boots yet, so none of this is acceptance evidence for
the calls themselves. `sh conformance/check-dump-guest.sh` runs `trace.debug-dump` on all three
machines with a disk behind each of QEMU's NVMe, virtio block and UFS devices
(QEMU 8.2 or later), then reads the disk images on the host and holds each to
the dump its guest says it wrote. `sh conformance/check-stop-guest.sh` runs `trace.stop-all` on all three
machines with LLDB attached from the host to the debug image's debugger stub
over a PCI serial port (a stop on connection, a breakpoint, a step, the
interrupt byte, a detach), and holds what LLDB saw to what the guest stopped. `sh conformance/check-devices-guest.sh` runs `device.dma-isolation` and `device.interrupts` on the
aarch64 machine with an SMMUv3 and two bus-mastering test devices (QEMU 8.0 or
later). `sh conformance/check-device-restart-guest.sh` runs `device.restart-under-load` on the
aarch64 machine with a virtio block function below a PCI Express root port
and behind the SMMUv3: the driver instance is failed ten times under load
and the kernel's teardown, function-level reset and replay keep the client
from seeing any of it. `sh conformance/check-device-hotplug-guest.sh` runs
`device.hotplug-removal` on the aarch64 machine with an empty PCI Express
hot-plug slot behind the SMMUv3: the script puts a virtio block card in the
slot and presses its attention button on QEMU's monitor when the image asks,
and the card arrives, is asked out, is torn out under load and is ejected. `sh conformance/check-gpu-guest.sh` does the same for the
§22 GPU cases and the KMetal driver contract on the paravirtual GPU, and `sh
conformance/check-power-guest.sh` for the Power suite: `power.10000-cycles`,
10,000 suspend-to-idle cycles through `TarwinPower`'s suspend path on each
machine's own processors, wake timer and interrupt controller;
`power.connected-standby`, 200 connected-standby cycles whose wake timers
start maintenance intervals inside one standby state before the machine ends
Running; `power.wake`, wakes by a flagged timer and by a device interrupt
through the machine's interrupt controller, WakeLocks and network patterns;
and `power.thermal`, the thermal policy on zones, the frequency ceiling and
scheduler classes. `sh conformance/check-network-guest.sh` runs
`net.packetdrill`: packetdrill-shaped active and passive opens, close,
reassembly/SACK, input validation, retransmission and timestamp scripts over
the kernel's Embedded Swift `TarwinTCP` transport on each machine, with every
outbound segment consumed in exact emission order.
The machines have no network device, temperature sensor or frequency
actuator.

### Conformance-owned QEMU-suite executor

`tarwin-qemu-suite-adapter` is the conformance-owned executor invoked once for
each enrolled emulator machine. Its arguments are the controller's sealed
`<arch> <serial> <build> <linux-build> <output-root> <plan>` invocation. The
Linux build field is empty for a qemu-suite row because no comparator trials
exist. It
requires `TARWIN_QEMU_SUITE_IMAGE_DIR` to contain two files for that machine:

- `<build>.<arch>.elf`, the conformance image QEMU boots with `-kernel`;
- `<build>.<arch>.<serial>.machine.tsv`, the machine-description sidecar.

The sidecar is exact TSV with header `tarwin-qemu-machine	v1`, terminator
`end	tarwin-qemu-machine`, unique keys, `nested` and `confidential` values of
`yes` or `no`, and on x64 a mutually exclusive `backend` of `vmx` or `svm`.
The executor rejects extra, missing or architecture-inappropriate keys. It
cross-checks the sidecar against the sealed plan, so a machine cannot choose
the refusal form of a conditional virtualization test after declaring the
facility, or claim execution evidence for a facility it does not expose. The
sidecar is inventory evidence, not result evidence: declaring a facility never
writes a passing row by itself.

The guest contract is deliberately small. QEMU receives the collection UUID,
sealed plan and exact test definitions through the `opt/tarwin/collection`,
`opt/tarwin/plan` and `opt/tarwin/definitions` firmware-configuration keys, and
writes its transcript to the first serial device. The guest begins with
`tarwin-qemu-suite	v2	26.11.1` (on rv64, whole lines of supervisor-firmware
output, at most 64 KiB, may precede it and are ignored) followed by collection, architecture, build,
SHA-256 digests of the byte-exact plan and definitions payloads, the machine processor count,
the started processor count and `begin	tarwin-qemu-suite`.
For each planned case it emits a `case-begin	<key>	<pass|fail>	<bytes>`
control line, exactly that many raw capture bytes, one LF delimiter and a
matching `case-end	<key>` line. It finishes with `end	tarwin-qemu-suite` and
`complete` or `incomplete`, then powers the virtual machine off so QEMU exits
zero. The adapter's delayed termination after a terminator is only cleanup of
a guest that failed that shutdown contract; the resulting signal never becomes
valid evidence. Captures are length-framed binary rather than text,
so control characters in kernel evidence cannot alter transcript structure.
The executor enforces the planned order and keys, the suite's capture and
transcript bounds, a maximum case count, exact replay of the inputs, and no
trailing bytes.

Only case frames in that bound transcript become result rows. QEMU stdout,
adapter messages and serial bytes outside valid frames are diagnostics, never
evidence. Before booting, the executor verifies the image is a regular file,
hashes it with SHA-256, checks comma-sensitive QEMU paths, discovers the
architecture's system emulator and `nice` from `PATH`, and composes the ISA's
virtualization machine shape (`virt` GICv3 on aarch64, VMX or SVM on x64 q35,
and the hypervisor/AIA shape on rv64). x64 uses KVM because TCG may omit VMX
or SVM after warning; a missing or mismatched hardware backend must fail the
enrolled machine rather than silently produce an easier CPU. QEMU runs sequentially in its own
process group under `nice -n 10`; a terminator starts bounded cleanup if the
guest has not powered off, while expiry escalates TERM and KILL to the group.
Only a zero-exit QEMU process is clean execution evidence. The executor verifies that the image hash is unchanged
afterwards. Missing tools, malformed input, a mismatched machine description,
QEMU failure, timeout, transcript corruption, replay or wrong-architecture
binding all exit nonzero without manufacturing missing rows.

`TARWIN_QEMU_SMP` (1–64), `TARWIN_QEMU_MEMORY_MIB` (64–65536) and
`TARWIN_QEMU_TIMEOUT_SECONDS` (1–7200) bound shared-machine resource use. On
rv64 the executor selects the newest ratified hypervisor CPU extension spelling
reported by the installed QEMU; `TARWIN_QEMU_RV64_CPU` may explicitly select a
CPU model for controlled inventories. x64 inventories enroll VMX and SVM as
separate machine descriptions. The adapter is an executor and archival
boundary, not a conformance implementation: it supplies no kernel behavior and
never substitutes host test results for a guest frame.

`swift run --package-path conformance tarwin-qemu-evidence-preflight /absolute/archive <serial>`
is the adapter-facing preflight for this handoff. It validates the exact
inventory row and controller definitions for one machine, reparses the
execution artifact and framed transcript through the controller's own deep
validator, and prints stable component/issue diagnostics instead of forcing a
laboratory to infer which binding failed from a single scorer rejection. Exit
zero means the execution handoff is internally valid, not that the semantic
health inside the captures has passed or that the collection receipt has been
sealed; final acceptance remains controller-only.

### Development milestones versus physical evidence

`swift run --package-path conformance tarwin-qemu-matrix /path/to/tarwin /new/output-dir`
is the three-ISA emulator matrix. It discovers a complete Embedded Swift
toolchain (`swift`, `swiftc`, `clang`, `ld.lld` and `llvm-objcopy`) and the three QEMU system
emulators and the `swiftq` compile queue from `PATH` (`SWIFT_TOOLCHAIN` may name
the toolchain directory; a named but incomplete toolchain blocks the run rather
than falling back to a different compiler, and `TARWIN_SWIFTQ` names the queue
command), then sequentially executes the existing freestanding
stage-two, debug-kernel
allocator/scheduler/console, IRQ/timer, and intact/payload-fault
read-only TRFS storage diagnostics for aarch64, x64 and rv64 under `nice -n 10`. A diagnostic whose freestanding harness is not yet implemented remains a planned `not-verified` row rather than disappearing from the matrix. It writes `matrix.tsv` with one machine-readable row per
development case, preserves UART and runner logs, never runs matrix rows in
parallel on shared build machines, and separates the verdicts: `fail` is an
executed diagnostic that contradicted the implementation (or timed out), while
`not-verified` is a missing emulator, shell, priority tool, compile queue,
capture or unimplemented freestanding harness. The run exits 1 when any row
failed, 2 when no failure occurred but evidence is missing or incomplete, and
0 only when every planned row passed. Each diagnostic runs in its own process group so timeout termination reaches both the monitor shell and its emulator. Each emulator run has a 600-second
default timeout, adjustable as `TARWIN_QEMU_TIMEOUT_SECONDS` for slow shared
hosts. These rows are emulator-development
evidence only: they are not W0/W1 signed-boot receipts, not §34 suite passes
and not performance evidence. The convenience guest/storage/Metal scripts
also discover `nice` through `PATH` and wrap every compiler or emulator
diagnostic in `nice -n 10`; the hosted end-to-end check uses filtered `-j 2`
SwiftPM invocations rather than a bare package test run.

On a Mac, run `sh conformance/check-storage-guest.sh` with TRFS's GuestIO value-type
transport present. Each ISA boots an independently linked debug guest twice against a
monitor-owned, read-only virtual disk: the intact file page must verify, and changing
one payload byte without changing the pinned metadata must be rejected. The runner
requires the exact guest verdict in addition to console completion. Set `CAPTURE_DIR`
to retain both UART logs for each ISA. These plaintext fixture runs are neither block
controller tests nor signed boot, encrypted storage, physical I/O or W5 acceptance.

On a Metal-capable Mac, `sh conformance/check-metal-host.sh` builds and runs the hosted
`metal-present-check` and requires its pixel-exact pass for both operations: the guest
presentation encoder, TVMM and MosaicMetal against actual offscreen pixels. The hosted pass
also covers bounded failure recovery of the presentation channel: stale or foreign
completion events release nothing, a compositor release ahead of the GPU completion fails
the channel exactly once with its pin retained until the drain, an indeterminate submission
fails in band rather than dropping silently, a command past its deadline pins nothing, a
trusted GPU failure event fails the channel in order, and a drain timeout never unpins.
Missing Metal is a nonzero exit, not a pass. The package normally uses the device owner's `drivers/tvgpu`;
set `TVGPU_PACKAGE` to an absolute peer checkout when testing an offline stack.

Run `sh conformance/check-metal-guest.sh` to link the Embedded guest-driver encoder into
the separate Arm, x64 and RV64 debug kernels. Each boots, submits both operations through a
fixed mailbox and private monitor serial relay, consumes the two receipts separately and
returns to its own kernel. After the render receipt, Mosaic pins the guest frame during its
copy to a separate offscreen backbuffer. The release receipt comes from that copy's completion;
the Mac verifies every pixel of both textures. The script captures each target's relay
transcript and requires positive evidence rather than exit status alone: the pixel-exact
pass line of both operations and the guest-relay device line must be present, and no line
may report the run NOT VERIFIED, so a boot that exits zero without relaying both passes
fails exactly as a refused run does. Requires the compositor from I/O v5 (main 3628).
The relay supplies a test clock sample and a prebound grant; it does not establish production
transport, a display latch, a host picker, signed W1 boot or W4/W11 acceptance.

For W0/W1 use a separate inventory with four tab-separated fields: `qemu aarch64 site tarwin-build`.
The adapter ABI is unchanged (the Linux build argument is empty); archive result rows use
`qemu` rather than `physical`. Collect tarboot-to-self-test, SMP with signed init, and actual
object and IPC suite logs. No HV fixture, debug-console screenshot or host unit test qualifies.
Use immutable build **set** IDs that identify all signed platform/profile images; capture the
exact artifact hash for each target. Combined scoring requires matching Arm build sets in both
inventories, verifies both collections independently, and accepts neither archive in place of the other.

The physical adapter records the observed `platform.form-factor` (desktop, laptop, development-board,
server, phone, tablet, console or other), with the approved machine identity in the capture. Its `.log`
starts with an exact `tarwin-form-factor-health<TAB>v1<TAB>26.11.1` prefix binding collection, key,
architecture, serial, Tarwin build, machine identity and role in canonical row order. The machine
identity is the approved inventory serial, the observation must be `complete`, the TSV role must be the
same role as the capture, and nonempty raw physical-inventory evidence must follow the terminator. A
header-only, reordered, stale, substituted or contradictory capture is missing evidence. Physical v8
definitions carry the format row and the complete allowed-role population so adapter and controller
cannot diverge. `ReferenceEvidenceKit` exposes the same role population, canonical prefix serializer
and capture-pair preflight parser to laboratory adapters; those conveniences share the controller's
implementation rather than defining a parallel dialect.
W10 needs at least one x64 desktop and one Arm laptop or development board; a battery flag is not proof.
The KMetal presentation cases (executed here through the hosted Metal backend) require actual per-client grants, clear/blit, two ordered completions,
bounded failure recovery and Mosaic presentation against a WorkInterval deadline. Matching wire
vectors alone do not prove any of those cases on a reference device.

### Native storage after measured entry (§§6.6, 19.4)

Add one final tab-separated field to each physical row, after the x64 backend if present:
`storage=nvme,virtio-blk` is an example, not a list of supported transports. List **every**
transport separately enrolled for this reference, using distinct IDs made of lowercase letters,
digits or hyphens (up to eight IDs of 1–32 characters). Use `storage=none` only if the approved
inventory enrolls none. A missing field leaves the inventory unknown and blocks that
reference; dropping a transport invalidates its archive. Do not put this field on QEMU rows.

Every reference must demonstrate denial under an unenrolled profile. That check claims no
native reads. Each enrolled transport additionally needs its own captures on that ISA:
a bounded read with exact completion and bytes; denial for a second requester, protected and
adjacent pages, and wrong-direction accesses; a stale generation unable to enable a queue;
a failed invalidation retaining the pins; and successful revocation before any reuse. The
queue-specific check must show the grant cannot start another queue, including an administrative
queue, or authorize a mount. Bind the actual profile, requester, domain, queue, generation
and observed hardware acknowledgments to the capture. The runner checks each capture's digest
and each result's target, serial, build and transport key. The adapter and reviewer must verify
the hardware observations in the log.
The fixed W1/PCR10 debug profile has no storage-enable transition. Neither its boot, hosted
I/O nor a monitor-backed disk can satisfy any native transport gate.

## Missing evidence and traceability

`swift run --package-path conformance tarwin-conformance --unverified` emits
a TSV backlog (status, ISA, serial or "-", key) and exits **1**. It reads no
lab devices and produces no receipts. Without an inventory it includes
both conditional branches (e.g. test nested execution **or** test refusal)
and battery metrics pending discovery. Scoring an incomplete archive also
names each affected case and budget, not just the missing device. Sealed
runs predating an expanded plan cannot pass using the old receipt.
Use `--qemu --unverified` for the W0/W1 development milestones alone,
`--qemu-suites --unverified` for the three-ISA emulator rehearsal, or
`--train --unverified` for the physical plus W0/W1 ledgers. Milestone rows are
labeled `qemu-aarch64` and rehearsal rows `qemu-suite-<isa>`; neither counts as
physical evidence.

| Spec | What each capture must show |
| --- | --- |
| §§1–4, 33, 36.1, 38 | Link map and signed service boundary; measured firmware and CPU admission; no ambient authority or fallback. Check train ABI, Driver API and TBIB windows, layers and changelog. For each TW decision cite the linked implementation and evidence for this build; a copy of the decision text is not proof. Bind canonical TRFS, KMetal and MosaicDisplay contracts; missing upstream inputs block acceptance. |
| §§23–24 | Execute mapped guest RAM and failed access after revocation on the selected architecture, including remote CPUs; verify register state, exits, timer and interrupt routing. Check admission/refusal against discovered optional features, assigned DMA/IRQ isolation, actual guest boots, firmware and vTPM; exercise each host service with valid and revoked grants. An instruction fixture or debug console boot cannot satisfy any guest OS or production service gate. |
| §§27–28 | Exercise each hook and permitted effect with an authenticated native probe, rejected authorization, map bounds, measured overhead, trace clock and counter ownership. Recover a panic record across warm reset, capture a debug dump, stop all CPUs, verify no release debugger. |
| §32 | For each limit independently: boundary, one beyond, policy override where specified, cleanup, no partial success and concurrent use. The `.log` starts with a strict `tarwin-limit-health` v3 prefix whose positional field population is sealed beside each decimal limit in the definitions archive; reordered rows are malformed even when every name is present. It is bound to the collection, architecture, build, rule and unit. A maximum records the accepted boundary count and rejected one-beyond count; the ring range records both accepted ends, both outside rejections and one rejected in-range non-power. It then records whether the specified policy/option override was exercised, `cleanup complete` and `partial-success none`. Concurrent evidence names the machine's logical processor population and simultaneous actor count; the counts must match, be at least two and not exceed 4,096, with `concurrent-use exercised`, `concurrent-overcommit none` and `concurrent-cleanup complete` before raw output. On a physical reference the machine population must also exactly equal the logical CPU count sealed in the reference-ISA feature inventory: AC-027's every-processor measurement is that machine, not a narrower width chosen by the limit capture. Malformed structure or missing reference-ISA population evidence is NOT VERIFIED; incorrect counts, incomplete cleanup, partial success, a partially populated concurrency measurement, a population contradiction, concurrent overcommit or absent concurrent exercise are FAIL. |
| §§34–35 | Independent suite results and ten-trial performance comparisons as above. Capture each diagnostic **and** its required build failure, refusal, fallback, termination, restart or panic. Build-time diagnostics are tied to the tested artifact, not triggered on a live kernel. |
| §36.2 | W0/W1 explicitly need platform QEMU boot and object/IPC evidence, not a debug guest. W2–W7 depend on the corresponding memory/loader, IPC/scheduler, device/GPU, storage/network, security and power suites. W8 requires Tessera and Linux guests; W9/W10 require ISA parity and hardware; W11 Android per-app surfaces; W12 every budget. Milestones depend on those captures and integration review, never a blanket pass flag. |
