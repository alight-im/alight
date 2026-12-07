import DocKit

/// Hosted conformance execution runner, capture and outcome contract.
///
/// Converted from `tessera-packages/tarwin/tarwin-arch-hosted/conformance/README.md`. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
/// The conversion preserves the source prose, tables, links and command
/// blocks as DocKit markdown nodes, represents lower-level headings as typed DocKit headings and
/// represents the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped.
@DocPage(title: "Hosted conformance execution", path: "tarwin/validation/hosted-conformance-execution")
enum HostedConformanceExecution {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        The kernel conformance suites of Tarwin.md section 34.1 executed natively:
        every case boots its own `TarwinArchHostedMachine` and drives the kernel
        packages' own production code on the machine's virtual CPUs, through the
        port conformances of `../kernel-ports` — so scheduler selections are the
        production run queue's, object enforcement is TarwinObject's own handle
        table, and machine state (frames, accounting, interrupt masking) behaves as
        it does in the kernel rather than in a bare host test.

        TarwinHosted.md HS-017: hosted runs are extra evidence, never a substitute
        for the aarch64, x64 and rv64 acceptance of section 1.4. The evidence
        envelope is shaped so it can never be upgraded into native acceptance: the
        headers (`tarwin-hosted-conformance`, `tarwin-hosted-case`) seal nothing the
        acceptance controller knows, and the index rows name the system
        `tarwin-hosted`. Inside the envelope the case rows use the exact acceptance
        outcome vocabularies, so a capture diffs row-for-row against the on-target
        run of the same key.

        ```sh
        swift run --package-path tarwin-arch-hosted/conformance tarwin-hosted-conformance --list
        swift run --package-path tarwin-arch-hosted/conformance tarwin-hosted-conformance \
          --output /new/output-dir [--build <id>] [--suite scheduling] [--case objects.handle-lifetime] \
          [--timeout <seconds>] [--in-process]
        ```

        `--list` emits the machine-readable wiring (key, suite, CPU count, title).
        A run executes the selected cases sequentially, each on a freshly booted
        machine with a manual counter and inside a child copy of the executable.
        That isolation is validation infrastructure, not part of the measurement:
        a crash or hang in one kernel path becomes that case's failed capture and
        cannot destroy or prevent the remaining evidence. The child's strict report
        travels through a dedicated file created in its one-shot capture directory,
        never through stdout or stderr, so kernel or harness diagnostics cannot
        truncate or inject machine-readable evidence. `--timeout` is the
        per-case wall-clock bound; `--in-process` remains for a debugger that
        deliberately wants direct execution. The driver creates the output directory
        (which must not already exist) before the first case runs, writes each
        `<key>.log` capture as that case completes and finishes the run with the
        `hosted-conformance.tsv` index, so completed evidence survives an interrupted
        driver and output mistakes do not consume a validation run first. Because keys
        and suite names are both TSV fields and capture path components, the writer
        refuses tokens outside its machine alphabet and duplicate capture names rather
        than corrupting or overwriting evidence. It exits 0 only when every executed
        case passed.

        Implemented suites so far:

        | Key | Content |
        | --- | --- |
        | `objects.types-rights-signals` | The sealed object type, generic right and signal population through production allocation, enforcement and observer paths |
        | `objects.handle-lifetime` | Install, duplicate-right enforcement, attenuation, close invalidation, double-close refusal |
        | `ipc.port` | Per-object completion order, post provenance, repeating credits, deferred-work process ownership, completion-ring backpressure and close invalidation |
        | `ipc.ring` | Shared-ring ordering and payload integrity at multiple strides, capacity and idle-notification edges, wrong-side refusal, geometry capture and permanent hostile-peer failure |
        | `ipc.call` | Service-wire routing, transaction matching, service-call state, direct switch and caller-context accounting |
        | `ipc.cancel` | Asynchronous Channel.call cancellation and deadline completion ownership exactly once, including response matching |
        | `ipc.peer-death` | Peer close consumes every outstanding asynchronous channel call exactly once as PeerClosed and leaves no transaction reusable |
        | `ipc.channel` | Bounded channel FIFO, byte quota, exact handle transfer, admission validation, peer-close draining, signals and copy-on-write snapshots |
        | `sched.precedence-starvation` | Class precedence both directions, idle class last, no lockout of ready work |
        | `sched.fairness` | Within-class fairness over a hundred yielded dispatches, cross-checked against machine accounting |
        | `sched.kernel-floating-point` | Bracket nesting, no switch inside a bracket, exact user-state restoration, bounded depth |
        | `sched.lazy-extended-vector` | One first-use trap per thread and unit, mask admission, state travelling across switches, no cross-thread leak |
        | `sched.inheritance-donation` | QoS donation through every wait channel, transitive propagation, exact ending, reclassification and malformed-edge refusal |
        | `sched.work-interval` | Owner-only interval control, membership capacity, epoch-bound charging and completion, deadline-risk boost and capacity-scaled accounting |
        | `sched.heterogeneous-placement` | Background/utility core confinement, ISA feature and sibling-isolation filters, energy-aware wake selection and thermal frequency ceilings |
        | `sched.preemption-critical-section` | Exact 20 µs preemption-off boundary, nested windows as one outermost section, invalid exits and permanent clock-failure closure |
        | `memory.cow` | Clone write isolation, untouched sharing, pinned lifetime and tag-carrying copies through `MemoryObjectSpace` |
        | `memory.file` | Pager-lease faults, atomic read-to-write upgrade, partial-page tail zeroing and private file copy-on-write |
        | `memory.compression-swap` | Compressed-page ownership and restoration plus encrypted shared swap publication, per-owner reference retirement and decrypting restoration |
        | `memory.purge-jetsam` | Whole-object volatile discard with pin refusal and loss reporting, victim ordering, footprint limits and bounded jetsam evidence |
        | `memory.large-pages` | Transparent 2 MiB promotion only for uniform populated contiguous extents, with exact split-before-mutation behavior |
        | `memory.tags` | Tag preservation and independence across shared aliases, seals and copy-on-write snapshots |
        | `memory.sva` | Device-binding permission checks, PASID identity and invalidation-acknowledged unbind |
        | `time.clock-page` | Shared-page architectural addresses, frame validation, seqlocked publication, suspended-clock refusal and monotonic/boot split across sleep |
        | `time.timer-deadlines` | Upward comparator conversion, exact deadline ordering, generation-checked cancellation, periodic phase accounting, CPU-clock identity binding and monotonic wake sleep refusal |
        | `sched.deadline-admission-budget` | Feasible admission, overcommit refusal, unentitled refusal, deadline precedence |
        | `allocator.type-isolation` | Exact type-keyed heap zones: a freed slot is never reissued to another type, while the owning type can reuse it after quarantine |
        | `allocator.zero-tag-quarantine` | Allocation zero-fill, synchronous memory-tag issue/free/reuse access behavior, and the untagged heap's quarantine grace interval |
        | `allocator.failure` | Invalid-shape refusal, clean exhaustion without phantom charging, single-attempt contexts and externally driven reclamation retry |
        | `loader.relocations` | Production RELR and authenticated-relative relocation application: nonempty tables of both kinds decoded, exact base addition, wrap and untagged refusal before any write, and storage-form signing through the hosted machine's pointer mechanism, never a plain pointer on aarch64 |
        | `loader.image-integrity` | Production signature admission over the tampered-image matrix: one changed bit anywhere refused, exact signature/train-note/build-identifier classification, truncated images, unpinned roots and unaccepted signer classes, with the pristine image admitted before and after |
        | `loader.page-integrity` | Production page-in verification of every executable page as stored, one-changed-bit and wrong-proof refusal, zeroed tails, truncated proofs, after-load tampering invalidating the image permanently |
        | `loader.expiry-revocation` | Production expiry and revocation admission: expired delivery units and certificates, not-yet-valid certificates, exact build-identifier revocation and other-build admission |
        | `loader.train-target` | Production train and target admission: later-train refusal, missing-CPU-feature refusal, cross-architecture refusal and signature failure outranking every later cause |
        | `loader.trust-state` | Production image trust-store and catalog state over the hosted machine boundary: signer-class enrollment and withdrawal, developer-mode admission, exact one-block judgement ownership, epoch reuse and rejudgement, monotonic revocation installation and day-boundary invalidation |
        | `sync.mutex-inheritance` | FIFO sleeping-mutex handoff under inverted waiter precedences over the production run queue, exact donation publication and recomputation at cancellation, ownership transfer at handoff rather than wake, capacity refusal and invalid-use refusal |
        | `sync.rwlock-writer-preference` | Writer preference over active readers, donation to every blocking owner, drain handoff to the earliest writer alone, batched reader grants and immediate reader readmission at writer cancellation |
        | `sync.wait-queue` | FIFO counted wakes, exact queued cardinality, generation-checked exactly-once cancellation and permanent completion waking every waiter once with late waiters completing immediately |
        | `security.speculation-cpu-model` | Train-versioned CPU mitigation-table admission, mandatory per-model mitigation completeness, sibling-job confinement and cross-job predictor-barrier policy |
        | `security.capability-only` | Capability-only sandbox authority: every ambient-authority form refused, malformed/missing/escaped capabilities rejected and exact family/right admission |
        | `security.cpu-admission` | Mandatory aarch64, x64 and rv64 feature admission, exact virtualization-backend alternatives, cross-architecture refusal and whole-SMP-set rejection |
        | `security.measured-firmware` | Release and developer-mode firmware measurement through tarboot's production SoC sequence on the hosted TPM: exact PCR 8/9 event order and digests, independent log replay bound to live registers across a warm reset, and refusal of substituted, truncated, misexpected or machine-mismatched measurement evidence |
        | `security.control-flow` | Production forward-edge and backward-edge hardening admission with hosted landing-pad and strict shadow-stack attack behavior, SMP exclusion of an incomplete CPU and no per-process exception |
        | `security.shadow-stack` | Production backward-edge hardening admission with exact call/return matching, non-consuming mismatch and underflow faults, and user-fault versus kernel-panic violation disposition |
        | `security.user-memory` | Kernel execution and direct access of user memory refused outside the copy window, tarwin-security's production copy gate performing bounded read/write copies, copy-fault containment and exact window closure |
        | `security.gated-writer` | Production protected page-table writes through the keyed gated writer: exact hardware-word validation, W^X and physical-role refusal, whole-page clearing, nested-write `busy` exclusion and direct-store protection faults |
        | `security.return-control-flow` | Return-control-flow enforcement through the same production hardening decision and hosted shadow-stack substitution sequence |
        | `security.indirect-control-flow` | Indirect-control-flow enforcement through production hardening admission and exact hosted landing-pad, undeclared-code and declaration-withdrawal behavior |
        | `security.code-pointer-integrity` | AArch64 production code-pointer-authentication admission with exact hosted key, modifier, signature and tamper binding |
        | `security.key-isolation` | Sealed-boot, user and file-system key state isolation, exact measurement/reference proof binding, relock, retirement and backend zeroization ownership |
        | `security.attestation-challenge` | Tarboot's production SoC measurement through the hosted TPM, handoff and whole-log verification against live registers, ordered kernel measurement transitions through the production TPM backend, and the challenge's nonce, measurement-catalog, installation-fact and DICE-chain binding with readiness ended by failure and soft reboot |
        | `power.10000-cycles` | The production suspend-cycle suite at its full 10,000-cycle count over real hosted-CPU parking, memory self-refresh, device-plane ordering and wake-alarm interruption |
        | `power.connected-standby` | Connected-standby admission, maintenance wake handling and return to Running over the same production suspend path |
        | `power.wake` | Wake-source ownership and authority, fixed network-pattern validation, sleep arming rollback and deferred process teardown |
        | `power.thermal` | Thermal-zone band selection, fail-closed frequency actuation, escalation allowances and scheduler-class protection |
        | `boot.ab-fallback` | Production protected A/B slot selection, countdown before entry, confirmation, exhaustion to recovery, refused-image charge, power-cut write atomicity and single-bit damage rejection over the 16-byte protected encoding |
        | `boot.rollback` | Production anti-rollback admission and confirmed-slot floor advancement through the hosted secure element mailbox: unconfirmed, unauthenticated and malformed success never moves the counter, exact monotonic advance, older-version refusal, and persistence across a warm reset |
        | `boot.recovery` | Production recovery reinstallation and repair over real TRFS volumes and the hosted TPM's protected-slot NV object: both dead slots reinstalled, non-recovery/forged/rollback/wrong-slot/update-delta refusal before writes, power-cut and torn-write atomicity with retry completion, and repair rewriting only damaged system or boot-set objects |
        | `boot.soft-reboot` | Production soft-reboot sequencing over hosted virtual CPUs: canonical boot-set and linked-kernel admission, PCR 12 measurement through the hosted TPM, termination/device/process quiesce, exact slot-try consumption, secondary-processor holding, handoff acceptance and services-budget accounting without firmware reset |
        | `boot.live-update` | Production live system activation over the hosted TPM: exact update-path selection, absent/capacity/mismatch refusal before use, PCR 11 measured mount, service restart and process binding migration, old-snapshot retirement at last exit, and fail-closed reboot requirement after post-measurement restart failure |
        | `device.dma-isolation` | Production kernel DMA group attachment, address choice, exact frame and direction installation, cross-domain refusal, resumable detach/invalidation/write-drain retirement, device-cache hazard ownership and safe IOVA reuse over the hosted IOMMU |
        | `device.interrupts` | Production enumeration, MSI and MSI-X programming and activation over the hosted hierarchy: exact remapped delivery on the target CPU, pending while masked, substituted-message refusal and level-pin in-service masking |
        | `device.restart-under-load` | Production transparent driver restart over real block and network queues under load: preservation before fencing, replacement attachment gating, in-order block replay under one fresh epoch, in-flight network loss with unsent packets kept, receive-buffer reclamation, stream-gap signalling and exact budgeted restart evidence |
        | `device.hotplug-removal` | Production hot-plug slot control over the hosted hierarchy's real slot registers: arrival power-up, link training and identity sequencing, attention-button removal request and abort-interval cancellation, orderly power-down after driver release, surprise removal in service, and slot power-fault loss reporting |
        | `gpu.memory-charging` | Production GPU memory charging and aliasing through TarwinGPU's ledger over TarwinObject's real job accounting and handle enforcement: wrong-owner and rights-free handle behavior, one-charge/one-release aliasing, ancestor accounting, system and device-local backing, object-limit refusal, handle-close lifetime and drain-gated uncharging |
        | `hv.access` | Production tarwin-hv create admission over hosted virtualization capabilities: authority alternatives, nested admission without nested-confidential isolation, exact unsupported/malformed feature distinction, population limit and object creation refusal |
        | `hv.creator-thread` | Production virtual-CPU creator ownership over real hosted guest execution: wrong-thread refusal runs nothing, creator entry executes instructions and exact hypercall/shutdown exits preserve architecture evidence |
        | `hv.map-protect-unmap` | Production guest-extent lifecycle over real stage two: mapped execution, exact write-trap MMIO evidence without partial writes, controlled release, and unmap/shootdown before backing reuse |
        | `hv.dirty-log` | Dirty-bit collection over real cached stage-two translations: invalidation precedes clearing so a later write through what was a dirty cached translation is not lost |
        | `hv.cancel-running` | Production request-exit composition over real running guest code: pre-entry latch cancellation and hardware kick of a running virtual CPU |
        | `hv.idle-interrupt` | Production idle-aware virtual-CPU state over a real wait-for-interrupt exit: the creator blocks outside hardware, cancellation wakes it without another entry, and a pending injected interrupt re-enters |
        | `hv.interrupt-injection` | Production aarch64 list-register injection over the machine interrupt bank, including special-INTID refusal and direct-injection file attachment |
        | `hv.exit.mmio` | Exact MMIO exit evidence for an unbacked stage-two store: address, write direction, width, transfer register, store data and explicit instruction completion before shutdown |
        | `hv.exit.hypercall` | Exact hypercall exit evidence: aarch64 HVC kind and immediate, architectural program-counter advancement and continuation into shutdown |
        | `hv.exit.system-register` | Exact system-register write/read exits: identifier, direction, source value, destination register and explicit completion of each trapped access |
        | `hv.exit.wait` | Wait-for-interrupt exit with no pending interrupt, then completion of the same architectural instruction once a production list-register interrupt is pending |
        | `hv.exit.exception` | Undefined-instruction exception evidence at the exact guest program counter, with stopped-vCPU state and backing memory still coherent for controlled continuation |
        | `hv.exit.debug` | Breakpoint evidence as the fixed debug exit at the exact stopped program counter, distinct from exception and shutdown |
        | `hv.exit.shutdown-reset` | Distinct reset and shutdown terminal reasons through the fixed virtual-CPU exit ABI, neither collapsed into cancellation nor into each other |
        | `hv.exit.port-io` | x64 port output/input exits with exact port, width, direction and low data bits, plus input completion through the stopped register bank |
        | `hv.timer-offset` | Architectural guest counter reads under exact wrapping offset arithmetic: initial offset, machine-counter advancement and stopped-vCPU offset reprogramming |
        | `hv.tsc-offset-scale` | x64 guest TSC evidence under fixed-point scaling before offset, exact scaled advancement and zero-multiplier refusal |
        | `hv.remote-shootdown` | Remote stage-two shootdown: a translation cached by one hosted CPU cannot survive production unmap retirement initiated on another CPU |
        | `hv.interrupt-routing` | Message-vector remapping into a direct-injection guest file: direct delivery without a host exit, exact acknowledgement, wrong-slot blocking and host rerouting |
        | `hv.nested-virtualization` | Production nested-engine composition over real trap-and-redirect outer hardware: register-window redirection, inner execution and writeback through the same stage-two memory, exact nested-entry completion and shared dirty evidence |
        | `hv.guest.pv-clock` | Production tarwin-time paravirtual clock conversion over the hosted guest platform: exact stable scaling, whole-machine pause exclusion, monotonic continuation and once-only pause acknowledgement |
        | `hv.guest.steal-time` | Production steal-time evidence and accrual over a real preempted hosted virtual CPU: open preemption unpublished, exact publication when scheduled, lane-bound preempted/running evidence and no-thread charging |
        | `hv.guest.spin-yield` | Production spin policy and directed-hint encoding through the hosted hypercall port: preempted-holder yield actuation, remembered kick wakeup and invalid-CPU refusal distinct from facility absence |
        | `hv.guest.detect` | Production x64/SMCCC/SBI hypervisor detection over hosted platform evidence: bare-metal absence, exact Tarwin and foreign feature offers, malformed-signature refusal and online-platform mutation refusal |
        | `probes.verifier-positive` | Production probe cost algebra and attachment ownership on a hosted virtual CPU: conservative sequence/branch/bounded-loop costs admitted exactly to the instruction bound, an at-bound probe attaching, image and map pins preceding hook publication and release only after drain, and every map kind exactly filling its quota |
        | `probes.verifier-negative` | Production probe refusal wholeness: one instruction beyond the bound, overflowing or refused cost composition, missing Probe resource, zero cost, wrong hook, absent image or hook token, excessive maps, no CPU, mismatched or repeated map objects, byte-quota overflow, verification or publication failure and attach-over-live all refused with every pin returned |
        | `probes.hooks` | Production probe hook semantics: observing hooks write maps and rings with no verdict, packet and endpoint filters admit exactly their verdict families, redirect resolution, exact-cost completion and over-cost/backwards-meter refusal, hook-point claim/arm/hit/drain ownership, rejected-hit counting, wrong-family context refusal and drain-held ownership |
        | `trace.log-filter-ring` | Boot-threshold, ordered exact-list, sampled and replacement filter decisions evaluating nothing for disabled entries, exact field and ordered delivery through the production ring, cut-and-marked long messages, backpressured and impossible-cursor entries never skipped, foreign-header refusal, full-ring loss counting, complete ordered concurrent logging from every hosted processor with exact loss counts, and nothing written outside the log's storage |
        | `trace.per-cpu-events` | Per-processor ring identity, disabled classes evaluating nothing, exact publication and decode of all nine kernel event classes, wrong-class/unencodable/unknown-processor refusals, reentered-emission loss accounting, complete ordered concurrent exchange with exact loss counts, and full-ring/impossible-tail loss without overwrite |
        | `trace.user-ring` | Per-thread user rings without system calls: disabled and foreign-thread writes evaluate nothing, all five LibTessera operation shapes round-trip through the service drain, invalid shapes take no slot, full/impossible-tail drops preserve evidence, reused slots are canonical, and per-processor threads fill independent rings in order |
        | `trace.monotonic` | Concurrent per-CPU ring publication through production `KernelTraceRings` on hosted virtual CPUs, machine-clock bounded ordering, stale-reading clamping, cross-CPU emission order and producer refusal of older records |
        | `trace.counters-ownership` | Production performance-counter access authority and session ownership over the hosted machine boundary: thread/process owner admission, Debug-resource system admission, owner-only programming/reading/stopping, saturating accumulation and exact destruction release |
        | `trace.counter-callchains` | Production stopped-thread frame-chain walking and counter-session sample publication: shadow-stack agreement, malformed-frame termination, owner/scope/session activity enforcement, sampled-instruction-led statistical records and exact canonical chain records at the bound |
        | `trace.panic-warm-reset` | Production panic orchestration on hosted virtual CPUs (maskable and forced non-maskable stops, exact per-CPU stop sources), the section 28.4 record written to the reserved region and mirrored into the firmware error store across a real warm reset, and next-boot collection byte-identical from both sources exactly once, validated through the production evidence reader |
        | `trace.debug-dump` | Production debug-image polled NVMe writer takeover of the hosted machine's NVMe controller through its register block: too-small partition, unsorted-extent and unmappable-memory refusals whole before any write, no dump from a release image, the committed dump validated by the production reader off the medium, payload byte-exact against the dumped memory, all DMA inside the composition-mapped work area with no IOMMU fault, nothing written outside the dump image, and requester detach before register unmapping at teardown |

        | `limits.cpus` | The 4,096-processor maximum through tarwin-mm's production kernel-stack machine-width admission: exact boundary construction for aarch64, x64 and rv64, zero and one-beyond refusal before publication, and simultaneous boundary construction on separate hosted processors |
        | `limits.physical-memory` | The 2^52-byte physical-memory ceiling through tarwin-mm's production memory-map validation: exact end-at-ceiling acceptance, one-byte-beyond and empty-map refusal, and simultaneous boundary evaluation on separate hosted processors |
        | `limits.numa-nodes` | The 64-NUMA-node maximum through the hosted machine's topology admission and installation: exact boundary acceptance, one-beyond/zero/malformed ownership or distance refusal, simultaneous boundary formation on separate hosted processors, and real CPU/memory/distance/access-cost behavior from the installed topology |
        | `limits.processes` | The 1,048,576-process system maximum through tarwin-object's production job-tree population admission: exact live boundary population of distinct process objects, one-more attachment and a one-wider policy refused whole, exact detach cleanup with readmission, and simultaneous process populations on separate hosted processors |
        | `limits.threads-default` | The 8,192-thread per-process default through production job-width resolution and process thread admission: exact boundary joins, one-more quota refusal without slot consumption, rollback cleanup with generation readmission and process-exit teardown, narrower-parent and stated-width resolution, and simultaneous process owners on separate hosted processors |
        | `limits.threads-policy` | The 65,536-thread creator-selected per-process maximum through the same production admission: exact boundary joins, one-more quota refusal without slot consumption, rollback cleanup with generation readmission and process-exit teardown, a one-wider job policy refused before publication, and simultaneous process owners on separate hosted processors |
        | `limits.handles-default` | The 65,536-handle per-process default through production job-width resolution, process backing admission and handle-table installation: exact boundary names resolving, one-more installation and one-deeper backing refused whole, exact process-exit drain and last-handle accounting, and simultaneous process owners on separate hosted processors |
        | `limits.handles-policy` | The 1,048,576-handle creator-selected per-process maximum through the same production admission: exact boundary names resolving, one-more installation, one-deeper backing and a one-wider job policy refused whole, exact process-exit drain and last-handle accounting, and simultaneous process owners on separate hosted processors |
        | `limits.channel-bytes` | The 65,536-byte message maximum through the production channel pair: exact boundary queueing and whole drain, one-beyond refusal before anything moves, refusal consuming nothing, and simultaneous boundary writers on separate hosted processors |
        | `limits.channel-handles` | The 64-handle message maximum through the same production admission: sixty-four distinct handles moving exactly once into the receiver, sixty-five refused as one batch with every name still in the sender, and simultaneous boundary writers on separate hosted processors |
        | `limits.queue-default` | The 1,024-message default channel depth through the production queue: exact boundary FIFO admission, the next write waiting without entering, complete drain cleanup and simultaneous actors on separate hosted processors filling and draining one shared boundary queue without overcommit |
        | `limits.queue-option` | The 65,536-message creator-selected channel depth through the same production queue: exact boundary FIFO admission, one-more waiting without entering, storage one message deeper refused at construction, complete drain cleanup and simultaneous actors on separate hosted processors filling and draining one shared boundary queue without overcommit |
        | `limits.port-packets` | The 65,536 pending-user-packet port maximum through production credit accounting: exact boundary admission, one more user post and kernel reservation refused without consumption, a one-deeper capacity accepting nothing, complete drain cleanup and simultaneous actors on separate hosted processors filling and draining one shared boundary port without overcommit |
        | `limits.ring-range-and-power-of-two` | Production ring attach admission of the inclusive power-of-two 64 to 65,536 entry range: exact boundary acceptance with a working full ring, exact below/above/non-power refusal leaving shared bytes untouched, and simultaneous boundary attaches on separate hosted processors without overcommit |
        | `limits.timers` | The 65,536-timer-per-process maximum through tarwin-time's production fixed-slot queue: exact reverse-ordered boundary admission, ordered whole drain, one more arming and one-deeper storage refused whole, generation reuse after cleanup and simultaneous process owners on separate hosted processors exercising the boundary without overcommit |
        | `limits.memory-object-bytes` | The 2^46-byte memory-object size ceiling through tarwin-mm's production object-space capacity admission: exact page-limit arithmetic at both architecture page sizes, no configuration for an unsupported page size, an over-ceiling capacity never constructing while small valid capacities do, an unsupported page size refused even over geometrically valid storage, the refusals consuming nothing, and simultaneous actors on separate hosted processors |
        | `limits.mappings` | The 1,048,576-mapping per-process maximum through tarwin-mm's production user address space: exact boundary fill of distinct mappings over one shared memory object with both edges resolving, the first mapping beyond the width and storage one record wider refused whole, complete drain cleanup admitting a later generation and simultaneous process owners on separate hosted processors |
        | `limits.virtual-machines` | The 64-virtual-machine per-process maximum through tarwin-hv's production guest admission: exact boundary populations admitted, the sixty-fifth refused as the population limit rather than an authority or feature failure, exact readmission after cleanup and simultaneous owners on separate hosted processors |
        | `limits.vcpus` | The 512-vCPU per-machine maximum through tarwin-hv's production vCPU admission: exact index and population boundary admission, the 513th vCPU refused both as the next index and at a full population, slot occupancy distinguished as busy, exact readmission after cleanup and simultaneous actors on separate hosted processors |
        | `limits.probe-instructions` | The 1,000,000 worst-case-instruction probe maximum through tarwin-probe's production cost algebra and hook-point publication: exact boundary composition and arming, one instruction beyond poisoning the algebra and refused before anything publishes, exact drain and re-arm cleanup and simultaneous actors on separate hosted processors |
        | `limits.probe-map-entries` | The 16,777,216-entry probe map maximum through tarwin-probe's production shape admission and integer-exact byte-quota division: exact boundary acceptance, one entry beyond and degenerate shapes refused with no entry offset resolving, and simultaneous actors on separate hosted processors |

        Supplemental hosted development evidence (deliberately not acceptance-catalog
        keys: the syscall coverage cases require the full valid and invalid call
        populations; the first security cases prove the hosted machine mechanism
        rather than the kernel security composition the acceptance keys require; the boot-entropy case exercises production boot composition for a boundary
        the acceptance catalog does not name; and the remaining `hosted.` rows are
        architecture-edge evidence beneath acceptance behavior rather than acceptance
        substitution):

        | Key | Content |
        | --- | --- |
        | `hosted.syscall.dispatch-origin-arguments` | LibTessera origin enforcement, assigned-number and signature refusals, x64 argument tails, observer pairing, process-exit handoff and ISA result discipline |
        | `hosted.syscall.user-copy-fault-isolation` | Byte-granular copies, argument-word alignment and endianness, range preflight, failed-input zeroing and primitive-backed dispatcher composition |
        | `hosted.security.user-memory` | Hosted execution controls: open kernel access before enablement, exact privileged faults after it and the checked user-copy window still open |
        | `hosted.security.control-flow` | Landing-pad enforcement in declared kernel code plus exact key/modifier/signature pointer authentication |
        | `hosted.security.shadow-stack` | Strict call/return matching, mismatch non-consumption and user-fault versus kernel-panic disposition |
        | `hosted.security.speculation` | Per-model entry history clearing and exact same-job versus cross-job prediction-barrier behavior |
        | `hosted.security.boot-entropy` | Production tarwin-boot seed transfer drawing exactly eight machine entropy words on a hosted CPU, with off-CPU and partial-fill publication refused |
        | `hosted.security.protected-memory` | Protected memory ownership, exact access refusal and destruction behavior over the hosted machine's protection primitives |
        | `hosted.security.user-copy-gate` | Production user-copy gates over hosted user-access controls: exact window state, interrupt masking, nesting and invalid-range refusal |
        | `hosted.boot.cpu-startup` | Hosted CPU-start firmware admission, exact startup state and refusal behavior through the boot composition edge |
        | `hosted.boot.serial-console` | Serial console registration, output and teardown over the hosted machine's serial device |
        | `hosted.boot.framebuffer-console` | Framebuffer console publication and drawing behavior over hosted firmware framebuffer memory |
        | `hosted.boot.runtime-services` | Runtime-service handoff and exact service behavior on the hosted firmware model |
        | `hosted.time.reference-calibration` | Hosted timer reference calibration and counter evidence through the production time port |
        | `hosted.power.idle-entry` | Production idle entry over the machine's real idle states, wake behavior and accounting evidence |
        | `hosted.power.frequency-actuation` | Production frequency actuation through shared and per-CPU hosted request registers, reschedule-driven convergence and exact machine frequency transitions |
        | `hosted.trace.panic-platform` | Panic-platform trace publication and teardown behavior over hosted machine panic state |
        | `hosted.trace.debug-image` | Production polled serial and NVMe debug-image writers over the hosted UART, controller, IOMMU, medium and teardown quarantine |
        | `hosted.memory.translation-invalidation` | Production exact translation invalidation across two hosted CPU caches, including neighbour preservation and cache-hit evidence |
        | `hosted.memory.shared-virtual-addressing` | Production shared-addressing bindings over hosted PASID DMA: real byte movement, exact write refusal, authenticated PRI identity, ATC revocation and stale-unbind invalidation |
        | `hosted.devices.interrupt-controller` | Production interrupt-controller composition over hosted lines, masking, delivery and CPU targeting |
        | `hosted.devices.mediated-firmware` | Trusted-enumeration mediated firmware service tables, exact process isolation, capability refusal and teardown over hosted PCI firmware state |
        | `hosted.devices.doorbell-grants` | Exact designated doorbell admission, write-only user access, device-visible stores, stale-epoch non-destruction and exact unmapping |
        | `hosted.devices.nvme-driver` | The production NVMe driver over the hosted controller, IOMMU translation, interrupts, queue behavior and exact storage I/O evidence |

        Build and test with the usual capped commands, for example
        `nice -n 10 swift test -j 2 --filter RunnerTests` from this directory.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
