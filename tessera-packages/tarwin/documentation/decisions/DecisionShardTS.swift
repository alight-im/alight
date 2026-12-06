import DocKit

/// Navigation for the `TS` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "TS decision shard", path: "tarwin/decisions/shards/ts")
enum DecisionShardTS {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("TS decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 194 Tarwin implementation decision pages whose identifier prefix is TS.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "TS-196", destination: "doc:tarwin/decisions/ts/ts-196-tarwin-as-guest-hypervisor-detection-is-4b25c2e7").docListItem()

        DocLink(title: "TS-195", destination: "doc:tarwin/decisions/ts/ts-195-steal-time-is-accrued-as-stealtimeaccrual-accounting-b91e46fb").docListItem()

        DocLink(title: "TS-194", destination: "doc:tarwin/decisions/ts/ts-194-tarwintime-reads-x64-aarch64-and-rv64-steal-time-d7c86655").docListItem()

        DocLink(title: "TS-193", destination: "doc:tarwin/decisions/ts/ts-193-tarwintime-reads-the-x64-paravirtual-clock-record-as-334864fb").docListItem()

        DocLink(title: "TS-192", destination: "doc:tarwin/decisions/ts/ts-192-deep-utc-timer-queues-use-the-same-andremoteneed-242fb73f").docListItem()

        DocLink(title: "TS-191", destination: "doc:tarwin/decisions/ts/ts-191-cross-cpu-deep-timer-lane-mutations-use-the-2d9eb79c").docListItem()

        DocLink(title: "TS-188", destination: "doc:tarwin/decisions/ts/ts-188-the-hosted-machine-s-per-cpu-deadline-comparator-8114408a").docListItem()

        DocLink(title: "TS-189", destination: "doc:tarwin/decisions/ts/ts-189-hosted-machine-system-sleep-is-a-validated-two-5b51437d").docListItem()

        DocLink(title: "TS-190", destination: "doc:tarwin/decisions/ts/ts-190-hosted-machine-timer-delivery-is-validated-as-exact-e6f0cb30").docListItem()

        DocLink(title: "TS-187", destination: "doc:tarwin/decisions/ts/ts-187-sleep-entry-is-a-machine-comparator-disarm-rendezvous-e85e4a04").docListItem()

        DocLink(title: "TS-185", destination: "doc:tarwin/decisions/ts/ts-185-published-clock-refresh-generations-are-explicitly-f6697006").docListItem()

        DocLink(title: "TS-184", destination: "doc:tarwin/decisions/ts/ts-184-every-clock-refresh-composition-lane-refresh-the-utc-212ca92b").docListItem()

        DocLink(title: "TS-183", destination: "doc:tarwin/decisions/ts/ts-183-machine-clock-refresh-targets-use-deepserveclockrefresh-as-52f76272").docListItem()

        DocLink(title: "TS-182", destination: "doc:tarwin/decisions/ts/ts-182-awake-clock-transitions-have-a-fixed-storage-machine-1e612a27").docListItem()

        DocLink(title: "TS-181", destination: "doc:tarwin/decisions/ts/ts-181-deepthreadcputimerqueue-and-deepprocesscputimerqueue-are-b9f7bf1f").docListItem()

        DocLink(title: "TS-180", destination: "doc:tarwin/decisions/ts/ts-180-deep-clock-transitions-have-interrupt-safe-forms-each-57706e5f").docListItem()

        DocLink(title: "TS-179", destination: "doc:tarwin/decisions/ts/ts-179-threadcpu-and-processcpu-accounting-transitions-have-a5c88104").docListItem()

        DocLink(title: "TS-177", destination: "doc:tarwin/decisions/ts/ts-177-deep-timer-lanes-and-utc-timer-queues-carry-445ef03d").docListItem()

        DocLink(title: "TS-176", destination: "doc:tarwin/decisions/ts/ts-176-deep-utc-timer-queues-use-the-same-bounded-61cc4052").docListItem()

        DocLink(title: "TS-161", destination: "doc:tarwin/decisions/ts/ts-161-kernel-thermal-reaction-is-one-composed-scheduler-0b1b04de").docListItem()

        DocLink(title: "TS-168", destination: "doc:tarwin/decisions/ts/ts-168-tarwin-time-deep-check-embedded-sh-compiles-the-bf48e2ff").docListItem()

        DocLink(title: "TS-001", destination: "doc:tarwin/decisions/ts/ts-001-encode-job-cpu-shares-as-parts-per-billion-b6dc772e").docListItem()

        DocLink(title: "TS-002", destination: "doc:tarwin/decisions/ts/ts-002-round-the-user-shadow-stack-requirement-up-to-22843580").docListItem()

        DocLink(title: "TS-003", destination: "doc:tarwin/decisions/ts/ts-003-release-threads-stopped-by-job-freeze-only-when-4ef37340").docListItem()

        DocLink(title: "TS-004", destination: "doc:tarwin/decisions/ts/ts-004-encode-scheduling-classes-in-increasing-precedence-a935e5f4").docListItem()

        DocLink(title: "TS-005", destination: "doc:tarwin/decisions/ts/ts-005-arm-a-deadline-thread-s-first-period-at-4fb691b1").docListItem()

        DocLink(title: "TS-006", destination: "doc:tarwin/decisions/ts/ts-006-compute-frequency-demand-as-the-saturated-sum-of-096d1f5f").docListItem()

        DocLink(title: "TS-007", destination: "doc:tarwin/decisions/ts/ts-007-publish-clocks-through-a-versioned-ten-word-little-f1eec878").docListItem()

        DocLink(title: "TS-008", destination: "doc:tarwin/decisions/ts/ts-008-let-a-leap-smear-and-an-ordinary-utc-0dea3d3a").docListItem()

        DocLink(title: "TS-009", destination: "doc:tarwin/decisions/ts/ts-009-refuse-system-sleep-for-a-future-monotonic-wake-0e0622a7").docListItem()

        DocLink(title: "TS-010", destination: "doc:tarwin/decisions/ts/ts-010-keep-at-most-one-qos-propagation-edge-per-0eb7d027").docListItem()

        DocLink(title: "TS-011", destination: "doc:tarwin/decisions/ts/ts-011-qos-inheritance-carries-the-thread-s-existing-virtual-f502cfee").docListItem()

        DocLink(title: "TS-012", destination: "doc:tarwin/decisions/ts/ts-012-processlaunchcontract-startuphandles-records-the-handles-e555bdd7").docListItem()

        DocLink(title: "TS-013", destination: "doc:tarwin/decisions/ts/ts-013-wake-cpu-and-operating-point-selection-first-obey-1b2b7d77").docListItem()

        DocLink(title: "TS-014", destination: "doc:tarwin/decisions/ts/ts-014-threadcreatecontract-userstackbase-is-the-first-usable-05639534").docListItem()

        DocLink(title: "TS-015", destination: "doc:tarwin/decisions/ts/ts-015-the-nonzero-power-controller-object-identity-authorizes-e4ec40d7").docListItem()

        DocLink(title: "TS-016", destination: "doc:tarwin/decisions/ts/ts-016-deadline-policy-replacement-retains-the-current-period-s-0b2df085").docListItem()

        DocLink(title: "TS-017", destination: "doc:tarwin/decisions/ts/ts-017-qos-and-deadline-class-transitions-rebase-a-thread-a1398189").docListItem()

        DocLink(title: "TS-018", destination: "doc:tarwin/decisions/ts/ts-018-run-queue-migration-transfers-only-quiesced-suspended-a75d31c5").docListItem()

        DocLink(title: "TS-019", destination: "doc:tarwin/decisions/ts/ts-019-coalesced-timer-irq-delivery-is-drained-in-bounded-c810bb69").docListItem()

        DocLink(title: "TS-020", destination: "doc:tarwin/decisions/ts/ts-020-workinterval-execution-is-normalized-as-actual-time-c0506183").docListItem()

        DocLink(title: "TS-021", destination: "doc:tarwin/decisions/ts/ts-021-idle-pull-donor-selection-chooses-the-donor-s-18b75460").docListItem()

        DocLink(title: "TS-022", destination: "doc:tarwin/decisions/ts/ts-022-preemption-tracing-measures-the-outermost-continuously-d2598bca").docListItem()

        DocLink(title: "TS-023", destination: "doc:tarwin/decisions/ts/ts-023-a-work-interval-boosts-its-members-to-userinteractive-a41a1097").docListItem()

        DocLink(title: "TS-024", destination: "doc:tarwin/decisions/ts/ts-024-cluster-utilization-for-frequency-selection-is-an-ewma-51a33239").docListItem()

        DocLink(title: "TS-035", destination: "doc:tarwin/decisions/ts/ts-035-smp-wake-routing-marshals-instantaneous-load-as-the-22e46ed6").docListItem()

        DocLink(title: "TS-036", destination: "doc:tarwin/decisions/ts/ts-036-wake-routing-preflights-run-queue-import-and-deadline-2b682326").docListItem()

        DocLink(title: "TS-028", destination: "doc:tarwin/decisions/ts/ts-028-idle-duration-prediction-is-the-interval-until-the-187a0f7a").docListItem()

        DocLink(title: "TS-029", destination: "doc:tarwin/decisions/ts/ts-029-idle-wake-latency-tolerance-is-the-minimum-caller-d18cd27f").docListItem()

        DocLink(title: "TS-030", destination: "doc:tarwin/decisions/ts/ts-030-thermal-restriction-is-enforced-as-caller-supplied-cpu-35113a0a").docListItem()

        DocLink(title: "TS-031", destination: "doc:tarwin/decisions/ts/ts-031-job-freeze-visibility-is-an-independent-userreturnstopped-ffefb3c7").docListItem()

        DocLink(title: "TS-032", destination: "doc:tarwin/decisions/ts/ts-032-periodic-intra-cluster-balancing-moves-at-most-one-180faea4").docListItem()

        DocLink(title: "TS-033", destination: "doc:tarwin/decisions/ts/ts-033-idle-pull-balancing-chooses-the-first-nonzero-load-625d2dd0").docListItem()

        DocLink(title: "TS-034", destination: "doc:tarwin/decisions/ts/ts-034-ready-thread-balancing-migrations-move-quiesced-machine-e6983d7f").docListItem()

        DocLink(title: "TS-025", destination: "doc:tarwin/decisions/ts/ts-025-jobpolicy-carries-a-realtimelimitppb-cap-on-the-total-4c7ff852").docListItem()

        DocLink(title: "TS-026", destination: "doc:tarwin/decisions/ts/ts-026-cluster-wide-deadline-admission-is-accounted-in-a-290a6e9f").docListItem()

        DocLink(title: "TS-027", destination: "doc:tarwin/decisions/ts/ts-027-processlaunchcontract-carries-requiredisafeatures-the-387c5b47").docListItem()

        DocLink(title: "TS-037", destination: "doc:tarwin/decisions/ts/ts-037-waitpropagation-reclassify-updates-the-stored-donation-9e0b91fb").docListItem()

        DocLink(title: "TS-038", destination: "doc:tarwin/decisions/ts/ts-038-exception-routing-collects-job-exception-channels-830aa89b").docListItem()

        DocLink(title: "TS-039", destination: "doc:tarwin/decisions/ts/ts-039-deadline-realtime-accounting-charges-a-reservation-to-the-7c599656").docListItem()

        DocLink(title: "TS-040", destination: "doc:tarwin/decisions/ts/ts-040-the-job-freeze-controller-commits-a-user-return-330df61f").docListItem()

        DocLink(title: "TS-041", destination: "doc:tarwin/decisions/ts/ts-041-smp-deadline-creation-charges-the-cluster-ledger-before-189099d2").docListItem()

        DocLink(title: "TS-042", destination: "doc:tarwin/decisions/ts/ts-042-idle-timer-composition-converts-a-boot-clock-wake-0eeaf1a2").docListItem()

        DocLink(title: "TS-043", destination: "doc:tarwin/decisions/ts/ts-043-process-termination-effects-commit-in-section-11-5-0e6bd111").docListItem()

        DocLink(title: "TS-044", destination: "doc:tarwin/decisions/ts/ts-044-machine-context-restore-treats-pointer-authentication-keys-43f4699f").docListItem()

        DocLink(title: "TS-045", destination: "doc:tarwin/decisions/ts/ts-045-a-realtime-revocation-keeps-the-old-period-release-030a6801").docListItem()

        DocLink(title: "TS-046", destination: "doc:tarwin/decisions/ts/ts-046-smp-reclassification-commits-queue-and-cluster-ledger-8d7afb5f").docListItem()

        DocLink(title: "TS-047", destination: "doc:tarwin/decisions/ts/ts-047-a-successful-published-clock-update-invokes-timer-8d1abd5d").docListItem()

        DocLink(title: "TS-048", destination: "doc:tarwin/decisions/ts/ts-048-job-thaw-reports-complete-released-or-pending-released-03532ded").docListItem()

        DocLink(title: "TS-049", destination: "doc:tarwin/decisions/ts/ts-049-user-shadow-stack-ownership-is-a-typeful-c099ef45").docListItem()

        DocLink(title: "TS-050", destination: "doc:tarwin/decisions/ts/ts-050-bootstrapcpu-slotstoragebytes-exposes-the-exact-stride-of-b77082c9").docListItem()

        DocLink(title: "TS-051", destination: "doc:tarwin/decisions/ts/ts-051-qos-implied-timer-tolerance-gives-deadline-strict-zero-59fe128d").docListItem()

        DocLink(title: "TS-052", destination: "doc:tarwin/decisions/ts/ts-052-extended-vector-laziness-is-a-per-thread-use-d55f00ca").docListItem()

        DocLink(title: "TS-053", destination: "doc:tarwin/decisions/ts/ts-053-threadcpu-and-processcpu-timer-queues-are-each-bound-1863663a").docListItem()

        DocLink(title: "TS-054", destination: "doc:tarwin/decisions/ts/ts-054-wait-propagation-edge-storage-is-compacted-and-sorted-888fd054").docListItem()

        DocLink(title: "TS-055", destination: "doc:tarwin/decisions/ts/ts-055-threadcpu-and-processcpu-accounting-opens-and-closes-512d4d84").docListItem()

        DocLink(title: "TS-056", destination: "doc:tarwin/decisions/ts/ts-056-processcpu-checkpoint-to-monotonic-conversion-divides-the-67f495e3").docListItem()

        DocLink(title: "TS-057", destination: "doc:tarwin/decisions/ts/ts-057-a-cluster-s-qos-frequency-boost-is-the-ebbf4a46").docListItem()

        DocLink(title: "TS-058", destination: "doc:tarwin/decisions/ts/ts-058-processcpu-timer-programming-snapshots-consumed-cpu-time-88f66d59").docListItem()

        DocLink(title: "TS-059", destination: "doc:tarwin/decisions/ts/ts-059-monotonic-timers-never-program-a-system-sleep-wake-bcde920f").docListItem()

        DocLink(title: "TS-060", destination: "doc:tarwin/decisions/ts/ts-060-eevdf-lag-is-frozen-exactly-when-a-thread-8c55fe99").docListItem()

        DocLink(title: "TS-061", destination: "doc:tarwin/decisions/ts/ts-061-architectural-counter-conversion-uses-the-full-uint64-36231f11").docListItem()

        DocLink(title: "TS-062", destination: "doc:tarwin/decisions/ts/ts-062-the-x64-architectural-timer-veneer-is-exactly-tarwin-7412367c").docListItem()

        DocLink(title: "TS-063", destination: "doc:tarwin/decisions/ts/ts-063-work-interval-frequency-demand-is-the-interval-s-7bf319e3").docListItem()

        DocLink(title: "TS-064", destination: "doc:tarwin/decisions/ts/ts-064-work-interval-membership-is-a-sorted-prefix-in-72ee7bcb").docListItem()

        DocLink(title: "TS-065", destination: "doc:tarwin/decisions/ts/ts-065-idle-pull-and-periodic-balancing-visit-ready-migration-ae92fdb0").docListItem()

        DocLink(title: "TS-066", destination: "doc:tarwin/decisions/ts/ts-066-eevdf-virtual-service-and-class-clock-arithmetic-carries-c2818d36").docListItem()

        DocLink(title: "TS-067", destination: "doc:tarwin/decisions/ts/ts-067-during-idle-pull-migration-a-candidate-whose-demand-9d863ff9").docListItem()

        DocLink(title: "TS-068", destination: "doc:tarwin/decisions/ts/ts-068-late-accounting-for-a-running-deadline-thread-is-d2b36af6").docListItem()

        DocLink(title: "TS-069", destination: "doc:tarwin/decisions/ts/ts-069-deadline-cluster-ledger-records-are-a-sorted-prefix-8b876ce2").docListItem()

        DocLink(title: "TS-070", destination: "doc:tarwin/decisions/ts/ts-070-processcpu-keeps-an-aggregate-completed-tick-count-and-8973c523").docListItem()

        DocLink(title: "TS-071", destination: "doc:tarwin/decisions/ts/ts-071-cpuaccountingmachine-is-the-serialized-composition-point-2e905fef").docListItem()

        DocLink(title: "TS-072", destination: "doc:tarwin/decisions/ts/ts-072-wait-propagation-edges-stay-in-stable-caller-owned-623ba14c").docListItem()

        DocLink(title: "TS-073", destination: "doc:tarwin/decisions/ts/ts-073-deadline-cluster-admission-uses-the-floor-of-the-b2f06886").docListItem()

        DocLink(title: "TS-074", destination: "doc:tarwin/decisions/ts/ts-074-a-cpu-time-checkpoint-at-or-behind-the-ba172ee7").docListItem()

        DocLink(title: "TS-075", destination: "doc:tarwin/decisions/ts/ts-075-cpuaccountingmachine-pairs-both-identities-in-an-execution-c0f3f3a6").docListItem()

        DocLink(title: "TS-076", destination: "doc:tarwin/decisions/ts/ts-076-runnable-slots-in-bootstrapcpu-are-indexed-in-flat-f368a424").docListItem()

        DocLink(title: "TS-077", destination: "doc:tarwin/decisions/ts/ts-077-firmware-cpu-capacity-uses-acpi-cppc-highest-performance-229c5fcf").docListItem()

        DocLink(title: "TS-078", destination: "doc:tarwin/decisions/ts/ts-078-occupied-slots-in-bootstrapcpu-are-indexed-by-an-1260cff3").docListItem()

        DocLink(title: "TS-079", destination: "doc:tarwin/decisions/ts/ts-079-a-serving-synchronous-ipc-receiver-slot-carries-the-257a41d0").docListItem()

        DocLink(title: "TS-080", destination: "doc:tarwin/decisions/ts/ts-080-scheduler-scans-that-inherently-inspect-every-runnable-2dbf1ec3").docListItem()

        DocLink(title: "TS-081", destination: "doc:tarwin/decisions/ts/ts-081-frequency-utilization-measurement-is-a-cumulative-per-cpu-41fc868a").docListItem()

        DocLink(title: "TS-082", destination: "doc:tarwin/decisions/ts/ts-082-frequency-governor-updates-are-transactional-across-222eee53").docListItem()

        DocLink(title: "TS-083", destination: "doc:tarwin/decisions/ts/ts-083-active-timer-audit-enumerates-the-first-count-entries-af68a0a5").docListItem()

        DocLink(title: "TS-084", destination: "doc:tarwin/decisions/ts/ts-084-scheduler-cpu-cluster-identifiers-presented-to-9c90e769").docListItem()

        DocLink(title: "TS-085", destination: "doc:tarwin/decisions/ts/ts-085-wait-edge-mutation-cascades-start-at-the-changed-48e60c3a").docListItem()

        DocLink(title: "TS-086", destination: "doc:tarwin/decisions/ts/ts-086-the-portable-scheduler-owns-kernelfloatingpoint-nesting-da43ac83").docListItem()

        DocLink(title: "TS-087", destination: "doc:tarwin/decisions/ts/ts-087-tarwintime-multi-shot-timers-preserve-the-exact-phase-4c436376").docListItem()

        DocLink(title: "TS-088", destination: "doc:tarwin/decisions/ts/ts-088-system-sleep-admission-for-timers-is-explicit-and-a709cfca").docListItem()

        DocLink(title: "TS-090", destination: "doc:tarwin/decisions/ts/ts-090-work-interval-core-placement-uses-the-interval-s-03419ac8").docListItem()

        DocLink(title: "TS-091", destination: "doc:tarwin/decisions/ts/ts-091-deadline-class-validation-imposes-only-the-physical-9d41db6f").docListItem()

        DocLink(title: "TS-092", destination: "doc:tarwin/decisions/ts/ts-092-tsc-deadline-and-sstc-compare-programming-preserve-every-9cf71fad").docListItem()

        DocLink(title: "TS-089", destination: "doc:tarwin/decisions/ts/ts-089-a-threadcpu-or-processcpu-timer-queue-carries-a-db8f9c9e").docListItem()

        DocLink(title: "TS-093", destination: "doc:tarwin/decisions/ts/ts-093-a-per-cpu-run-queue-holds-64-resident-07283452").docListItem()

        DocLink(title: "TS-094", destination: "doc:tarwin/decisions/ts/ts-094-runnable-threads-of-each-class-are-nodes-of-94c3538f").docListItem()

        DocLink(title: "TS-095", destination: "doc:tarwin/decisions/ts/ts-095-classes-with-a-12-2-starvation-bound-keep-b4b3ac8b").docListItem()

        DocLink(title: "TS-096", destination: "doc:tarwin/decisions/ts/ts-096-a-runnable-thread-stopped-at-the-user-return-022960c0").docListItem()

        DocLink(title: "TS-097", destination: "doc:tarwin/decisions/ts/ts-097-at-most-bootstrapcpu-deadlineresidentlimit-64-threads-c5cb72e3").docListItem()

        DocLink(title: "TS-098", destination: "doc:tarwin/decisions/ts/ts-098-each-queue-counts-its-residents-by-effective-class-a641bc82").docListItem()

        DocLink(title: "TS-099", destination: "doc:tarwin/decisions/ts/ts-099-slot-and-index-readers-in-bootstrapcpu-are-mutating-dcd7d4fb").docListItem()

        DocLink(title: "TS-100", destination: "doc:tarwin/decisions/ts/ts-100-the-scheduler-s-hook-site-for-27-3-cae1953f").docListItem()

        DocLink(title: "TS-101", destination: "doc:tarwin/decisions/ts/ts-101-core-scheduling-25-8-is-enforced-where-a-35b9f324").docListItem()

        DocLink(title: "TS-102", destination: "doc:tarwin/decisions/ts/ts-102-the-kernel-composes-core-scheduling-25-8-once-0aa301f7").docListItem()

        DocLink(title: "TS-103", destination: "doc:tarwin/decisions/ts/ts-103-every-function-of-tarwin-time-is-anycontext-clock-489e9139").docListItem()

        DocLink(title: "TS-105", destination: "doc:tarwin/decisions/ts/ts-105-a-context-switch-event-says-whether-the-thread-cf5d1fac").docListItem()

        DocLink(title: "TS-106", destination: "doc:tarwin/decisions/ts/ts-106-the-x64-deadline-timer-probe-tarwin-time-tests-2f650523").docListItem()

        DocLink(title: "TS-107", destination: "doc:tarwin/decisions/ts/ts-107-the-run-queue-bootstrapcpu-and-its-slot-table-888d4b73").docListItem()

        DocLink(title: "TS-108", destination: "doc:tarwin/decisions/ts/ts-108-a-machine-that-runs-threads-under-schedulerheart-switches-24a60ff3").docListItem()

        DocLink(title: "TS-109", destination: "doc:tarwin/decisions/ts/ts-109-wake-placement-on-a-multiprocessor-reads-a-placement-b190e404").docListItem()

        DocLink(title: "TS-110", destination: "doc:tarwin/decisions/ts/ts-110-an-idle-cpu-finds-its-donor-on-the-26440f64").docListItem()

        DocLink(title: "TS-111", destination: "doc:tarwin/decisions/ts/ts-111-every-coordinator-operation-on-one-thread-reclassify-1672735c").docListItem()

        DocLink(title: "TS-112", destination: "doc:tarwin/decisions/ts/ts-112-periodic-balancing-inside-a-cluster-reads-the-placement-d2c94447").docListItem()

        DocLink(title: "TS-113", destination: "doc:tarwin/decisions/ts/ts-113-an-idle-pull-or-a-periodic-balance-examines-0d4976e7").docListItem()

        DocLink(title: "TS-114", destination: "doc:tarwin/decisions/ts/ts-114-the-on-target-scheduling-probe-is-one-scenario-bac6c079").docListItem()

        DocLink(title: "TS-115", destination: "doc:tarwin/decisions/ts/ts-115-the-x64-scheduling-probe-tarwin-sched-tests-d76449df").docListItem()

        DocLink(title: "TS-116", destination: "doc:tarwin/decisions/ts/ts-116-the-multiprocessor-on-target-scheduling-probe-tarwin-sched-1c0c732f").docListItem()

        DocLink(title: "TS-117", destination: "doc:tarwin/decisions/ts/ts-117-a-job-s-cap-on-reserved-deadline-budget-ee414ea2").docListItem()

        DocLink(title: "TS-118", destination: "doc:tarwin/decisions/ts/ts-118-preemption-off-windows-section-12-9-are-measured-d1a150a7").docListItem()

        DocLink(title: "TS-119", destination: "doc:tarwin/decisions/ts/ts-119-the-rv64-run-of-the-multiprocessor-scheduling-probe-2ad83817").docListItem()

        DocLink(title: "TS-120", destination: "doc:tarwin/decisions/ts/ts-120-the-x64-run-of-the-multiprocessor-scheduling-probe-d0eb077f").docListItem()

        DocLink(title: "TS-121", destination: "doc:tarwin/decisions/ts/ts-121-section-12-7-rule-1-says-the-scheduler-a4596464").docListItem()

        DocLink(title: "TS-122", destination: "doc:tarwin/decisions/ts/ts-122-schedulersmpcoordinator-holds-its-cluster-slot-and-segment-c8a3a0cb").docListItem()

        DocLink(title: "TS-123", destination: "doc:tarwin/decisions/ts/ts-123-section-26-4-rule-1-orders-the-thermal-b85c39b5").docListItem()

        DocLink(title: "TS-124", destination: "doc:tarwin/decisions/ts/ts-124-a-cluster-s-thermal-class-caps-section-26-5602a65a").docListItem()

        DocLink(title: "TS-125", destination: "doc:tarwin/decisions/ts/ts-125-the-scheduler-s-side-of-the-section-12-4e931735").docListItem()

        DocLink(title: "TS-126", destination: "doc:tarwin/decisions/ts/ts-126-section-17-1-has-the-counters-calibrated-at-ded0dbf0").docListItem()

        DocLink(title: "TS-127", destination: "doc:tarwin/decisions/ts/ts-127-the-kernel-reads-no-real-time-clock-hostedtimekeeper-bc00d064").docListItem()

        DocLink(title: "TS-128", destination: "doc:tarwin/decisions/ts/ts-128-hostedtimekeeper-sleep-authorizedby-park-afterwake-is-the-776db6db").docListItem()

        DocLink(title: "TS-129", destination: "doc:tarwin/decisions/ts/ts-129-a-cpu-is-brought-into-the-clocks-only-463ea201").docListItem()

        DocLink(title: "TS-130", destination: "doc:tarwin/decisions/ts/ts-130-what-the-kernel-s-timers-owe-one-system-7fe7789e").docListItem()

        DocLink(title: "TS-131", destination: "doc:tarwin/decisions/ts/ts-131-section-17-1-s-boot-calibration-is-one-65540835").docListItem()

        DocLink(title: "TS-132", destination: "doc:tarwin/decisions/ts/ts-132-on-a-machine-with-acpi-the-second-reference-24f773a8").docListItem()

        DocLink(title: "TS-133", destination: "doc:tarwin/decisions/ts/ts-133-the-scheduler-s-per-thread-mask-is-the-51e33d56").docListItem()

        DocLink(title: "TS-134", destination: "doc:tarwin/decisions/ts/ts-134-the-machine-side-of-the-lazy-units-is-5cc474c6").docListItem()

        DocLink(title: "TS-135", destination: "doc:tarwin/decisions/ts/ts-135-on-x64-x64lazytiles-in-tarwin-sched-ports-one-5dca9bce").docListItem()

        DocLink(title: "TS-136", destination: "doc:tarwin/decisions/ts/ts-136-tarwinschedkernel-tarwin-sched-sched-kernel-is-the-743c4549").docListItem()

        DocLink(title: "TS-137", destination: "doc:tarwin/decisions/ts/ts-137-a-sleep-to-a-deadline-in-kernelscheduler-arms-ed11eb73").docListItem()

        DocLink(title: "TS-138", destination: "doc:tarwin/decisions/ts/ts-138-the-multiprocessor-scheduling-probes-tarwin-sched-tests-93ca4ad3").docListItem()

        DocLink(title: "TS-139", destination: "doc:tarwin/decisions/ts/ts-139-kernelscheduler-idle-chooses-the-idle-state-itself-under-5f79637b").docListItem()

        DocLink(title: "TS-140", destination: "doc:tarwin/decisions/ts/ts-140-a-cluster-s-periodic-work-in-tarwinschedkernel-is-d2440c51").docListItem()

        DocLink(title: "TS-141", destination: "doc:tarwin/decisions/ts/ts-141-interruptthreadwork-wakes-at-most-kernelschedulerpolicy-46c572c2").docListItem()

        DocLink(title: "TS-142", destination: "doc:tarwin/decisions/ts/ts-142-amends-ts-112-balancecluster-moves-a-thread-to-8d3bddb0").docListItem()

        DocLink(title: "TS-143", destination: "doc:tarwin/decisions/ts/ts-143-kernelscheduler-direct-runs-the-thread-states-of-a-b22e78e2").docListItem()

        DocLink(title: "TS-144", destination: "doc:tarwin/decisions/ts/ts-144-the-deadline-of-a-direct-operation-is-a-2f8bdc12").docListItem()

        DocLink(title: "TS-145", destination: "doc:tarwin/decisions/ts/ts-145-kernelscheduler-withpropagation-runs-a-body-on-the-one-93e5cb27").docListItem()

        DocLink(title: "TS-146", destination: "doc:tarwin/decisions/ts/ts-146-amends-ts-136-the-run-queue-of-processor-be4a80d6").docListItem()

        DocLink(title: "TS-147", destination: "doc:tarwin/decisions/ts/ts-147-bootstrapcpu-replyandwait-forwarded-by-schedulerheart-and-8d1b6e5d").docListItem()

        DocLink(title: "TS-148", destination: "doc:tarwin/decisions/ts/ts-148-the-slack-cap-of-section-17-2-rule-5526f2c1").docListItem()

        DocLink(title: "TS-149", destination: "doc:tarwin/decisions/ts/ts-149-the-native-timer-path-carries-the-slack-cap-b8eb546d").docListItem()

        DocLink(title: "TS-150", destination: "doc:tarwin/decisions/ts/ts-150-tarwinschedkernel-is-the-scheduler-half-of-the-a7c83994").docListItem()

        DocLink(title: "TS-151", destination: "doc:tarwin/decisions/ts/ts-151-work-interval-execution-slices-are-observed-by-0b627e48").docListItem()

        DocLink(title: "TS-152", destination: "doc:tarwin/decisions/ts/ts-152-kernelscheduler-exports-section-12-11-measurements-through-afaf89cf").docListItem()

        DocLink(title: "TS-153", destination: "doc:tarwin/decisions/ts/ts-153-the-multiprocessor-scheduling-probes-compose-one-80b06004").docListItem()

        DocLink(title: "TS-154", destination: "doc:tarwin/decisions/ts/ts-154-kernelscheduler-extendedvectorfirstuse-is-the-kernel-3638fe84").docListItem()

        DocLink(title: "TS-155", destination: "doc:tarwin/decisions/ts/ts-155-oneshottimers-maximumslots-publishes-the-fixed-65-536-da79ae9a").docListItem()

        DocLink(title: "TS-156", destination: "doc:tarwin/decisions/ts/ts-156-a-failed-lazy-unit-first-use-is-fail-ab0e1fdf").docListItem()

        DocLink(title: "TS-157", destination: "doc:tarwin/decisions/ts/ts-157-lazy-unit-save-memory-has-a-pinned-pool-0b87ab25").docListItem()

        DocLink(title: "TS-158", destination: "doc:tarwin/decisions/ts/ts-158-permanent-removal-from-the-scheduler-is-the-lazy-536e954f").docListItem()

        DocLink(title: "TS-159", destination: "doc:tarwin/decisions/ts/ts-159-a-live-thread-s-relative-priority-and-requested-2248bb65").docListItem()

        DocLink(title: "TS-162", destination: "doc:tarwin/decisions/ts/ts-162-deepticklesscpu-is-the-portable-one-shot-comparator-state-ba1cdd52").docListItem()

        DocLink(title: "TS-163", destination: "doc:tarwin/decisions/ts/ts-163-deeptimerlane-tarwin-time-deep-is-the-per-cpu-1195b214").docListItem()

        DocLink(title: "TS-164", destination: "doc:tarwin/decisions/ts/ts-164-tarwin-time-deep-adapts-the-three-architectural-f99ae872").docListItem()

        DocLink(title: "TS-165", destination: "doc:tarwin/decisions/ts/ts-165-tarwin-time-deep-composes-cross-subsystem-timer-coalescing-8f61d6f1").docListItem()

        DocLink(title: "TS-166", destination: "doc:tarwin/decisions/ts/ts-166-tarwin-time-deep-separates-clock-publication-from-per-9e9d7d1b").docListItem()

        DocLink(title: "TS-167", destination: "doc:tarwin/decisions/ts/ts-167-deeputctimerqueue-is-the-deep-owner-boundary-for-wall-7a2fcff3").docListItem()

        DocLink(title: "TS-160", destination: "doc:tarwin/decisions/ts/ts-160-a-frequency-cluster-s-coordinated-performance-state-table-03c380b1").docListItem()

        DocLink(title: "TS-169", destination: "doc:tarwin/decisions/ts/ts-169-a-frequency-domain-containing-cpus-of-different-machine-fc6d4e5f").docListItem()

        DocLink(title: "TS-170", destination: "doc:tarwin/decisions/ts/ts-170-scheduler-machine-composition-is-ownership-preserving-2bde27a1").docListItem()

        DocLink(title: "TS-171", destination: "doc:tarwin/decisions/ts/ts-171-section-12-9-trace-evidence-is-checked-by-8148af61").docListItem()

        DocLink(title: "TS-172", destination: "doc:tarwin/decisions/ts/ts-172-deep-timer-interrupt-service-is-split-at-the-57e9e7e7").docListItem()

        DocLink(title: "TS-173", destination: "doc:tarwin/decisions/ts/ts-173-owning-cpu-timer-mutations-in-tarwin-time-deep-489a07c3").docListItem()

        DocLink(title: "TS-174", destination: "doc:tarwin/decisions/ts/ts-174-deep-check-embedded-sh-holds-both-the-tarwintimedeep-fb0d571e").docListItem()

        DocLink(title: "TS-175", destination: "doc:tarwin/decisions/ts/ts-175-timer-migration-is-exact-ownership-transfer-never-cancel-55614fb4").docListItem()

        DocLink(title: "TS-186", destination: "doc:tarwin/decisions/ts/ts-186-sleep-resume-is-a-machine-clock-refresh-generation-3c4d2fe1").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
