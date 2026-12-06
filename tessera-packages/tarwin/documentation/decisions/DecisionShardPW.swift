import DocKit

/// Navigation for the `PW` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "PW decision shard", path: "tarwin/decisions/shards/pw")
enum DecisionShardPW {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("PW decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 151 Tarwin implementation decision pages whose identifier prefix is PW.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "PW-161", destination: "doc:tarwin/decisions/pw/pw-161-clusterfrequencyactuator-has-write-observing-forms-of-f55907ed").docListItem()

        DocLink(title: "PW-160", destination: "doc:tarwin/decisions/pw/pw-160-acpifrequencyclusters-forms-the-fixed-tables-d7fdf8b6").docListItem()

        DocLink(title: "PW-159", destination: "doc:tarwin/decisions/pw/pw-159-devicetreefrequencyclusters-forms-the-fixed-tables-de9c9ad4").docListItem()

        DocLink(title: "PW-158", destination: "doc:tarwin/decisions/pw/pw-158-devicetreeoperatingpoint-performancelevel-preserves-the-b8848fbf").docListItem()

        DocLink(title: "PW-157", destination: "doc:tarwin/decisions/pw/pw-157-kernelfrequencycomposition-in-power-kernel-is-the-shared-aec478d5").docListItem()

        DocLink(title: "PW-155", destination: "doc:tarwin/decisions/pw/pw-155-kernelenergystate-is-failable-and-validates-at-24206b23").docListItem()

        DocLink(title: "PW-154", destination: "doc:tarwin/decisions/pw/pw-154-kernelpowerdeadlinerouter-owns-one-deep-lane-s-power-6ec0b77f").docListItem()

        DocLink(title: "PW-151", destination: "doc:tarwin/decisions/pw/pw-151-devicesleeploglink-in-kernel-log-is-the-composition-facing-1931f648").docListItem()

        DocLink(title: "PW-152", destination: "doc:tarwin/decisions/pw/pw-152-powercallmachine-powerthermalevaluationapplied-is-the-08b4aa76").docListItem()

        DocLink(title: "PW-153", destination: "doc:tarwin/decisions/pw/pw-153-the-power-service-deadline-and-thermal-poll-deadline-abe1fb9b").docListItem()

        DocLink(title: "PW-150", destination: "doc:tarwin/decisions/pw/pw-150-powercallmachine-powerwakelockended-is-the-exact-kernel-3609d4cc").docListItem()

        DocLink(title: "PW-147", destination: "doc:tarwin/decisions/pw/pw-147-power-ports-tests-mwaitidleprobe-runs-x64idleport-itself-8989dc23").docListItem()

        DocLink(title: "PW-146", destination: "doc:tarwin/decisions/pw/pw-146-kernelpacketwakedispatcher-in-kernel-net-wake-is-the-7508496f").docListItem()

        DocLink(title: "PW-145", destination: "doc:tarwin/decisions/pw/pw-145-kernelwakesourcespace-armforsleep-token-through-is-the-2b396635").docListItem()

        DocLink(title: "PW-144", destination: "doc:tarwin/decisions/pw/pw-144-wakesourceregistry-keeps-the-registrations-armed-for-the-2b014fb3").docListItem()

        DocLink(title: "PW-143", destination: "doc:tarwin/decisions/pw/pw-143-packetwakebindingset-armforsleep-and-disarmforsleep-are-260ad5e8").docListItem()

        DocLink(title: "PW-142", destination: "doc:tarwin/decisions/pw/pw-142-packetwakebindingset-is-the-fixed-multi-device-dispatch-3ea6d79f").docListItem()

        DocLink(title: "PW-141", destination: "doc:tarwin/decisions/pw/pw-141-the-composition-s-thermal-poll-timer-is-programmed-ce7a88a0").docListItem()

        DocLink(title: "PW-140", destination: "doc:tarwin/decisions/pw/pw-140-packetwakedevicebinding-is-the-per-device-join-between-9c8d8f09").docListItem()

        DocLink(title: "PW-139", destination: "doc:tarwin/decisions/pw/pw-139-power-ports-tests-aarch64idleprobe-runs-armidleport-itself-411e04fa").docListItem()

        DocLink(title: "PW-138", destination: "doc:tarwin/decisions/pw/pw-138-power-ports-tests-rv64idleprobe-runs-rvidleport-itself-on-996ed9fb").docListItem()

        DocLink(title: "PW-137", destination: "doc:tarwin/decisions/pw/pw-137-the-x64-halt-idle-probe-chooses-an-embedded-368bdcea").docListItem()

        DocLink(title: "PW-135", destination: "doc:tarwin/decisions/pw/pw-135-the-power-service-s-powerinfo-baseline-publication-is-0d8b7861").docListItem()

        DocLink(title: "PW-136", destination: "doc:tarwin/decisions/pw/pw-136-kernelthermalspace-can-own-a-caller-pinned-kernelpowerpage-ad1438e1").docListItem()

        DocLink(title: "PW-134", destination: "doc:tarwin/decisions/pw/pw-134-kernelthermalspace-can-own-a-caller-pinned-53892652").docListItem()

        DocLink(title: "PW-133", destination: "doc:tarwin/decisions/pw/pw-133-kernelthermalspace-owns-a-caller-pinned-bc436f85").docListItem()

        DocLink(title: "PW-001", destination: "doc:tarwin/decisions/pw/pw-001-thermal-bands-escalate-the-tarwin-26-4-policy-889ab819").docListItem()

        DocLink(title: "PW-002", destination: "doc:tarwin/decisions/pw/pw-002-kernel-wakelock-objects-carry-the-libtessera-uint32-kind-dc9b0751").docListItem()

        DocLink(title: "PW-003", destination: "doc:tarwin/decisions/pw/pw-003-the-power-shared-page-stores-the-64-byte-8fd1fecd").docListItem()

        DocLink(title: "PW-004", destination: "doc:tarwin/decisions/pw/pw-004-connected-standby-support-is-a-boot-platform-capability-bf7c006d").docListItem()

        DocLink(title: "PW-005", destination: "doc:tarwin/decisions/pw/pw-005-wake-lock-tables-use-caller-pinned-fixed-slots-a3042178").docListItem()

        DocLink(title: "PW-006", destination: "doc:tarwin/decisions/pw/pw-006-network-wake-patterns-are-exact-fixed-inline-matches-b73dddcb").docListItem()

        DocLink(title: "PW-007", destination: "doc:tarwin/decisions/pw/pw-007-power-schedulewake-alarms-use-boot-time-one-shot-c83acfa9").docListItem()

        DocLink(title: "PW-008", destination: "doc:tarwin/decisions/pw/pw-008-power-plane-validation-uses-caller-pinned-scratch-of-1800a700").docListItem()

        DocLink(title: "PW-009", destination: "doc:tarwin/decisions/pw/pw-009-energy-account-slots-carry-an-intrusive-doubly-linked-105f833d").docListItem()

        DocLink(title: "PW-010", destination: "doc:tarwin/decisions/pw/pw-010-thermal-zones-are-fixed-generationed-slots-registered-by-65f8ec94").docListItem()

        DocLink(title: "PW-011", destination: "doc:tarwin/decisions/pw/pw-011-connected-standby-maintenance-wakeups-use-a-kernel-914313d6").docListItem()

        DocLink(title: "PW-012", destination: "doc:tarwin/decisions/pw/pw-012-power-off-and-restart-use-the-validated-dependent-21e9fc69").docListItem()

        DocLink(title: "PW-013", destination: "doc:tarwin/decisions/pw/pw-013-wake-source-registrations-carry-intrusive-owner-hash-96cdd531").docListItem()

        DocLink(title: "PW-014", destination: "doc:tarwin/decisions/pw/pw-014-a-power-plane-transaction-cursor-is-noncopyable-the-1e7d00ac").docListItem()

        DocLink(title: "PW-015", destination: "doc:tarwin/decisions/pw/pw-015-system-sleep-admission-treats-every-live-power-b48de96e").docListItem()

        DocLink(title: "PW-016", destination: "doc:tarwin/decisions/pw/pw-016-the-portable-suspend-composer-orders-platform-entry-as-f4ddd08f").docListItem()

        DocLink(title: "PW-017", destination: "doc:tarwin/decisions/pw/pw-017-wake-source-registrations-carry-explicit-per-suspend-armed-5f92acaf").docListItem()

        DocLink(title: "PW-018", destination: "doc:tarwin/decisions/pw/pw-018-system-sleep-admission-consumes-the-folded-timerwakeplan-3e94dda0").docListItem()

        DocLink(title: "PW-019", destination: "doc:tarwin/decisions/pw/pw-019-wakealarms-sleepwakeplan-including-is-the-canonical-fold-9e0b3558").docListItem()

        DocLink(title: "PW-020", destination: "doc:tarwin/decisions/pw/pw-020-systemsleep-admit-requires-an-explicit-timerwakeplan-821246db").docListItem()

        DocLink(title: "PW-021", destination: "doc:tarwin/decisions/pw/pw-021-system-sleep-admission-requires-the-folded-304b1a2c").docListItem()

        DocLink(title: "PW-022", destination: "doc:tarwin/decisions/pw/pw-022-systemsleep-retains-the-exact-folded-timerwakeplan-with-an-e9cff7c8").docListItem()

        DocLink(title: "PW-023", destination: "doc:tarwin/decisions/pw/pw-023-battery-usage-reporting-samples-every-open-energy-account-e6ce8d00").docListItem()

        DocLink(title: "PW-024", destination: "doc:tarwin/decisions/pw/pw-024-cpu-energy-models-are-exact-per-frequency-operating-857bd3e4").docListItem()

        DocLink(title: "PW-025", destination: "doc:tarwin/decisions/pw/pw-025-thermal-class-quotas-are-conservative-cpu-ns-reservations-0fbe3bb1").docListItem()

        DocLink(title: "PW-026", destination: "doc:tarwin/decisions/pw/pw-026-energyledger-treats-frequency-zero-exclusively-as-the-idle-b88845c7").docListItem()

        DocLink(title: "PW-027", destination: "doc:tarwin/decisions/pw/pw-027-the-system-power-state-is-one-serialized-machine-f4b42750").docListItem()

        DocLink(title: "PW-028", destination: "doc:tarwin/decisions/pw/pw-028-each-system-power-state-change-is-one-kernel-6353266a").docListItem()

        DocLink(title: "PW-029", destination: "doc:tarwin/decisions/pw/pw-029-a-zone-s-fair-serious-and-critical-thresholds-e5df851e").docListItem()

        DocLink(title: "PW-030", destination: "doc:tarwin/decisions/pw/pw-030-the-cpu-throttle-percentage-published-in-the-power-c985cea6").docListItem()

        DocLink(title: "PW-031", destination: "doc:tarwin/decisions/pw/pw-031-the-suspend-resume-cycles-of-the-power-suite-c1bc472a").docListItem()

        DocLink(title: "PW-032", destination: "doc:tarwin/decisions/pw/pw-032-the-runner-s-result-is-written-as-the-b1bef842").docListItem()

        DocLink(title: "PW-033", destination: "doc:tarwin/decisions/pw/pw-033-the-kernel-side-of-wakelock-acquire-decides-in-ea1a88c4").docListItem()

        DocLink(title: "PW-034", destination: "doc:tarwin/decisions/pw/pw-034-wake-lock-timeouts-are-a-per-kind-policy-5928f78f").docListItem()

        DocLink(title: "PW-035", destination: "doc:tarwin/decisions/pw/pw-035-power-schedulewake-checks-tessera-power-wake-then-the-4933312f").docListItem()

        DocLink(title: "PW-036", destination: "doc:tarwin/decisions/pw/pw-036-a-trapping-power-read-copies-the-64-byte-39e50488").docListItem()

        DocLink(title: "PW-037", destination: "doc:tarwin/decisions/pw/pw-037-the-power-calls-reach-the-kernel-through-one-cd9d96cb").docListItem()

        DocLink(title: "PW-038", destination: "doc:tarwin/decisions/pw/pw-038-on-the-qemu-machines-the-suspend-platform-is-d8a0b191").docListItem()

        DocLink(title: "PW-039", destination: "doc:tarwin/decisions/pw/pw-039-on-the-qemu-machines-the-wake-capable-device-29777f61").docListItem()

        DocLink(title: "PW-040", destination: "doc:tarwin/decisions/pw/pw-040-a-wake-source-that-cannot-be-armed-refuses-625492b5").docListItem()

        DocLink(title: "PW-041", destination: "doc:tarwin/decisions/pw/pw-041-power-thermal-supplies-temperatures-and-records-a296d9f4").docListItem()

        DocLink(title: "PW-042", destination: "doc:tarwin/decisions/pw/pw-042-ratios-the-power-policy-needs-at-full-64-2830c9f3").docListItem()

        DocLink(title: "PW-043", destination: "doc:tarwin/decisions/pw/pw-043-authority-over-the-power-resource-s-operations-is-c9e84128").docListItem()

        DocLink(title: "PW-044", destination: "doc:tarwin/decisions/pw/pw-044-a-dedicated-polling-cpu-10-5-rule-2-a8292671").docListItem()

        DocLink(title: "PW-045", destination: "doc:tarwin/decisions/pw/pw-045-from-the-admission-of-a-sleep-or-the-f2d79c4d").docListItem()

        DocLink(title: "PW-046", destination: "doc:tarwin/decisions/pw/pw-046-one-transition-at-a-time-powerresourcepolicy-admits-a-fdfdc2aa").docListItem()

        DocLink(title: "PW-047", destination: "doc:tarwin/decisions/pw/pw-047-a-wake-source-carries-two-independent-bits-enabled-8a11ed8a").docListItem()

        DocLink(title: "PW-048", destination: "doc:tarwin/decisions/pw/pw-048-the-power-service-s-cpu-policy-is-a-b7e39c30").docListItem()

        DocLink(title: "PW-049", destination: "doc:tarwin/decisions/pw/pw-049-the-power-plane-of-26-3-is-built-ab262f9f").docListItem()

        DocLink(title: "PW-050", destination: "doc:tarwin/decisions/pw/pw-050-the-kernel-asks-devicekit-is-one-request-per-ba76926d").docListItem()

        DocLink(title: "PW-051", destination: "doc:tarwin/decisions/pw/pw-051-the-board-supplies-two-waits-devicesleepbudget-one-for-79698777").docListItem()

        DocLink(title: "PW-052", destination: "doc:tarwin/decisions/pw/pw-052-devicesleepdriver-measures-the-device-phase-of-each-c26fe129").docListItem()

        DocLink(title: "PW-053", destination: "doc:tarwin/decisions/pw/pw-053-a-device-s-wake-source-an-interrupt-or-4473e0c5").docListItem()

        DocLink(title: "PW-054", destination: "doc:tarwin/decisions/pw/pw-054-a-cpu-s-idle-states-are-one-validated-c347a480").docListItem()

        DocLink(title: "PW-055", destination: "doc:tarwin/decisions/pw/pw-055-wake-latency-is-the-whole-delay-from-a-e1bccf40").docListItem()

        DocLink(title: "PW-056", destination: "doc:tarwin/decisions/pw/pw-056-in-suspend-to-idle-and-connected-standby-a-87a77823").docListItem()

        DocLink(title: "PW-057", destination: "doc:tarwin/decisions/pw/pw-057-the-scheduler-s-idle-governor-is-given-the-67661201").docListItem()

        DocLink(title: "PW-058", destination: "doc:tarwin/decisions/pw/pw-058-idle-residency-is-recorded-per-cpu-and-state-858da821").docListItem()

        DocLink(title: "PW-059", destination: "doc:tarwin/decisions/pw/pw-059-the-conformance-guest-s-power-10000-cycles-builds-64dfbb83").docListItem()

        DocLink(title: "PW-060", destination: "doc:tarwin/decisions/pw/pw-060-devicetree-idle-states-are-read-by-devicetreeidlestates-ebc5d471").docListItem()

        DocLink(title: "PW-061", destination: "doc:tarwin/decisions/pw/pw-061-the-tables-follow-the-kernel-s-cpu-order-6aebd7bc").docListItem()

        DocLink(title: "PW-062", destination: "doc:tarwin/decisions/pw/pw-062-devicetree-thermal-zones-are-read-by-af9953d9").docListItem()

        DocLink(title: "PW-063", destination: "doc:tarwin/decisions/pw/pw-063-on-the-hosted-machine-the-suspend-path-s-6d4c29f6").docListItem()

        DocLink(title: "PW-064", destination: "doc:tarwin/decisions/pw/pw-064-acpi-idle-states-are-read-by-acpiidlestates-product-a8cee4d4").docListItem()

        DocLink(title: "PW-065", destination: "doc:tarwin/decisions/pw/pw-065-a-processor-s-lpi-revision-0-is-flattened-99e97137").docListItem()

        DocLink(title: "PW-066", destination: "doc:tarwin/decisions/pw/pw-066-an-entry-register-becomes-an-idleentry-only-when-04e463c0").docListItem()

        DocLink(title: "PW-067", destination: "doc:tarwin/decisions/pw/pw-067-acpiidlestates-refuses-the-whole-read-rather-than-reading-b5140a9b").docListItem()

        DocLink(title: "PW-068", destination: "doc:tarwin/decisions/pw/pw-068-acpi-thermal-zones-are-read-by-acpithermalzones-every-ba201dbf").docListItem()

        DocLink(title: "PW-069", destination: "doc:tarwin/decisions/pw/pw-069-the-power-and-thermal-paths-log-through-kernellog-5d8e3f06").docListItem()

        DocLink(title: "PW-070", destination: "doc:tarwin/decisions/pw/pw-070-the-thermal-poll-logs-the-state-in-force-eaf332df").docListItem()

        DocLink(title: "PW-071", destination: "doc:tarwin/decisions/pw/pw-071-the-log-sites-are-the-nested-package-tarwin-f8ffb880").docListItem()

        DocLink(title: "PW-072", destination: "doc:tarwin/decisions/pw/pw-072-the-cpu-energy-model-of-26-5-is-37887947").docListItem()

        DocLink(title: "PW-073", destination: "doc:tarwin/decisions/pw/pw-073-an-operating-point-s-power-is-its-opp-0ca1d026").docListItem()

        DocLink(title: "PW-074", destination: "doc:tarwin/decisions/pw/pw-074-devicetreeoperatingpoints-refuses-the-whole-read-rather-efa8aa36").docListItem()

        DocLink(title: "PW-075", destination: "doc:tarwin/decisions/pw/pw-075-the-scheduler-s-inputs-come-from-the-same-80602f6c").docListItem()

        DocLink(title: "PW-076", destination: "doc:tarwin/decisions/pw/pw-076-on-an-acpi-machine-the-cpu-energy-model-0de58d41").docListItem()

        DocLink(title: "PW-077", destination: "doc:tarwin/decisions/pw/pw-077-pct-psd-ppc-and-cpc-are-read-with-787fdc57").docListItem()

        DocLink(title: "PW-078", destination: "doc:tarwin/decisions/pw/pw-078-cpc-is-read-for-revisions-1-2-and-4ef2d96a").docListItem()

        DocLink(title: "PW-079", destination: "doc:tarwin/decisions/pw/pw-079-acpiperformancestates-refuses-the-whole-read-rather-than-a877a5b1").docListItem()

        DocLink(title: "PW-080", destination: "doc:tarwin/decisions/pw/pw-080-the-kernel-profile-owner-of-wakelock-objects-and-ce760a0b").docListItem()

        DocLink(title: "PW-081", destination: "doc:tarwin/decisions/pw/pw-081-a-wakelock-stops-holding-power-when-its-last-76373a48").docListItem()

        DocLink(title: "PW-082", destination: "doc:tarwin/decisions/pw/pw-082-for-wakelock-acquire-the-handle-is-installed-and-a4a3e74b").docListItem()

        DocLink(title: "PW-083", destination: "doc:tarwin/decisions/pw/pw-083-no-two-power-completions-share-a-source-object-62861adf").docListItem()

        DocLink(title: "PW-084", destination: "doc:tarwin/decisions/pw/pw-084-object-info-for-a-wakelock-version-1-is-f450b65f").docListItem()

        DocLink(title: "PW-085", destination: "doc:tarwin/decisions/pw/pw-085-a-due-wake-posts-its-completion-with-the-7a6502bb").docListItem()

        DocLink(title: "PW-086", destination: "doc:tarwin/decisions/pw/pw-086-a-suspend-platform-states-what-its-timer-tables-fa3b2ad0").docListItem()

        DocLink(title: "PW-087", destination: "doc:tarwin/decisions/pw/pw-087-the-hosted-machine-s-suspend-platform-over-the-3928c6b9").docListItem()

        DocLink(title: "PW-088", destination: "doc:tarwin/decisions/pw/pw-088-the-boot-instant-of-the-wake-plan-is-478eaab3").docListItem()

        DocLink(title: "PW-089", destination: "doc:tarwin/decisions/pw/pw-089-the-machine-s-form-is-machineform-tarwinpower-read-26a807b7").docListItem()

        DocLink(title: "PW-090", destination: "doc:tarwin/decisions/pw/pw-090-a-description-that-states-no-form-no-chassis-b2afe2a2").docListItem()

        DocLink(title: "PW-091", destination: "doc:tarwin/decisions/pw/pw-091-a-cpu-enters-an-idle-state-through-cpuidlestateset-dc6a07e1").docListItem()

        DocLink(title: "PW-092", destination: "doc:tarwin/decisions/pw/pw-092-a-state-firmware-or-the-processor-rejects-is-bcd51615").docListItem()

        DocLink(title: "PW-093", destination: "doc:tarwin/decisions/pw/pw-093-the-architecture-ports-are-in-the-nested-package-1e242ac5").docListItem()

        DocLink(title: "PW-094", destination: "doc:tarwin/decisions/pw/pw-094-on-a-cpu-with-usable-monitor-mwait-the-f6b2ab01").docListItem()

        DocLink(title: "PW-095", destination: "doc:tarwin/decisions/pw/pw-095-x64haltidleport-is-the-port-of-an-x64-cpu-006608e1").docListItem()

        DocLink(title: "PW-096", destination: "doc:tarwin/decisions/pw/pw-096-both-x64-ports-admit-idleentry-portread-only-when-58fe2753").docListItem()

        DocLink(title: "PW-097", destination: "doc:tarwin/decisions/pw/pw-097-the-cluster-frequency-hardware-of-a-target-f4d6c101").docListItem()

        DocLink(title: "PW-098", destination: "doc:tarwin/decisions/pw/pw-098-the-x64-frequency-port-x64performanceport-writes-a-request-a5b9baa2").docListItem()

        DocLink(title: "PW-099", destination: "doc:tarwin/decisions/pw/pw-099-the-rv64-frequency-port-rvperformanceport-writes-the-sbi-12f83799").docListItem()

        DocLink(title: "PW-100", destination: "doc:tarwin/decisions/pw/pw-100-registers-in-system-memory-a-cpc-register-an-43c82995").docListItem()

        DocLink(title: "PW-101", destination: "doc:tarwin/decisions/pw/pw-101-on-a-kernel-with-more-than-one-cpu-26a76951").docListItem()

        DocLink(title: "PW-102", destination: "doc:tarwin/decisions/pw/pw-102-a-cpu-adds-the-interval-it-is-in-b1997b2a").docListItem()

        DocLink(title: "PW-103", destination: "doc:tarwin/decisions/pw/pw-103-a-cpu-counts-itself-as-running-for-a-b837a01a").docListItem()

        DocLink(title: "PW-104", destination: "doc:tarwin/decisions/pw/pw-104-energyaccountingmachine-wraps-a-cpu-s-schedulermachine-and-6900910c").docListItem()

        DocLink(title: "PW-105", destination: "doc:tarwin/decisions/pw/pw-105-the-spec-says-a-packet-matching-registered-wake-a5e9f68f").docListItem()

        DocLink(title: "PW-106", destination: "doc:tarwin/decisions/pw/pw-106-packetwakewatch-is-the-per-device-switch-of-that-dfe25a52").docListItem()

        DocLink(title: "PW-107", destination: "doc:tarwin/decisions/pw/pw-107-in-the-power-suite-s-cycle-runner-a-eb024b69").docListItem()

        DocLink(title: "PW-108", destination: "doc:tarwin/decisions/pw/pw-108-a-device-the-kernel-matches-for-is-matched-6292c85e").docListItem()

        DocLink(title: "PW-109", destination: "doc:tarwin/decisions/pw/pw-109-26-2-has-the-power-service-see-who-d7ff54cb").docListItem()

        DocLink(title: "PW-110", destination: "doc:tarwin/decisions/pw/pw-110-the-calls-the-power-service-makes-with-its-bf57c784").docListItem()

        DocLink(title: "PW-111", destination: "doc:tarwin/decisions/pw/pw-111-26-4-rule-1-takes-thermal-zones-from-68de4ee9").docListItem()

        DocLink(title: "PW-114", destination: "doc:tarwin/decisions/pw/pw-114-26-2-makes-interrupts-of-wake-capable-devices-1049d442").docListItem()

        DocLink(title: "PW-120", destination: "doc:tarwin/decisions/pw/pw-120-a-firmware-zone-s-polling-period-is-kept-2130e986").docListItem()

        DocLink(title: "PW-121", destination: "doc:tarwin/decisions/pw/pw-121-thermalpoll-registerfirmwarezone-is-the-boot-path-s-atomic-2998c489").docListItem()

        DocLink(title: "PW-122", destination: "doc:tarwin/decisions/pw/pw-122-kernelthermalspace-evaluateandapply-now-machine-is-the-436013fa").docListItem()

        DocLink(title: "PW-124", destination: "doc:tarwin/decisions/pw/pw-124-the-x64-idle-ports-enter-hlt-and-processor-0844298d").docListItem()

        DocLink(title: "PW-126", destination: "doc:tarwin/decisions/pw/pw-126-the-conformance-guest-s-power-10000-cycles-enters-fab0350b").docListItem()

        DocLink(title: "PW-127", destination: "doc:tarwin/decisions/pw/pw-127-the-conformance-guest-gains-power-connected-standby-200-41efcde6").docListItem()

        DocLink(title: "PW-128", destination: "doc:tarwin/decisions/pw/pw-128-hostedwakesources-interrupt-reads-the-armed-token-before-063234fc").docListItem()

        DocLink(title: "PW-129", destination: "doc:tarwin/decisions/pw/pw-129-the-thermal-policy-revises-an-already-published-powerinfo-515e5953").docListItem()

        DocLink(title: "PW-130", destination: "doc:tarwin/decisions/pw/pw-130-the-hosted-kernel-composition-builds-its-frequency-b9455157").docListItem()

        DocLink(title: "PW-131", destination: "doc:tarwin/decisions/pw/pw-131-the-composition-facing-kernel-log-join-is-the-52433a40").docListItem()

        DocLink(title: "PW-132", destination: "doc:tarwin/decisions/pw/pw-132-thermal-pressure-propagation-is-one-fixed-capacity-machine-3ceb3502").docListItem()

        DocLink(title: "PW-148", destination: "doc:tarwin/decisions/pw/pw-148-power-ports-tests-rv64performanceprobe-runs-2fd3dea0").docListItem()

        DocLink(title: "PW-149", destination: "doc:tarwin/decisions/pw/pw-149-power-ports-tests-aarch64performanceprobe-runs-the-3dc508dd").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
