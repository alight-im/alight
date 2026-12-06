import DocKit

/// Navigation for the `PN` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "PN decision shard", path: "tarwin/decisions/shards/pn")
enum DecisionShardPN {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("PN decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 73 Tarwin implementation decision pages whose identifier prefix is PN.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "PN-074", destination: "doc:tarwin/decisions/pn/pn-074-bootdiagnosticsource-exports-a-kernel-dump-only-after-06e9a5a8").docListItem()

        DocLink(title: "PN-073", destination: "doc:tarwin/decisions/pn/pn-073-tarwin-panic-inspect-renders-an-exported-panic-record-b67aa6bd").docListItem()

        DocLink(title: "PN-072", destination: "doc:tarwin/decisions/pn/pn-072-the-hosted-panic-composition-uses-the-hosted-platform-2b44f66c").docListItem()

        DocLink(title: "PN-071", destination: "doc:tarwin/decisions/pn/pn-071-readpanicevidence-and-validatepanicevidence-additionally-043a050b").docListItem()

        DocLink(title: "PN-070", destination: "doc:tarwin/decisions/pn/pn-070-exact-panic-evidence-validation-lives-in-tarwin-trace-2850610e").docListItem()

        DocLink(title: "PN-069", destination: "doc:tarwin/decisions/pn/pn-069-bootdiagnosticsource-accepts-a-previous-kernel-s-panic-bcdae252").docListItem()

        DocLink(title: "PN-001", destination: "doc:tarwin/decisions/pn/pn-001-tarwinpanic-does-not-define-the-panic-record-s-1d5dc81e").docListItem()

        DocLink(title: "PN-002", destination: "doc:tarwin/decisions/pn/pn-002-every-panic-carries-a-paniccause-a-section-35-f4261116").docListItem()

        DocLink(title: "PN-003", destination: "doc:tarwin/decisions/pn/pn-003-a-kernel-trap-site-whose-number-is-not-6b776b02").docListItem()

        DocLink(title: "PN-004", destination: "doc:tarwin/decisions/pn/pn-004-a-fault-taken-in-kernel-mode-resumes-only-f4d6c00b").docListItem()

        DocLink(title: "PN-005", destination: "doc:tarwin/decisions/pn/pn-005-each-cpu-captures-its-own-registers-and-backtrace-ce73312f").docListItem()

        DocLink(title: "PN-006", destination: "doc:tarwin/decisions/pn/pn-006-the-record-s-register-payload-for-a-cpu-d37d466f").docListItem()

        DocLink(title: "PN-007", destination: "doc:tarwin/decisions/pn/pn-007-other-cpus-are-stopped-with-a-maskable-stop-4a22aa6a").docListItem()

        DocLink(title: "PN-008", destination: "doc:tarwin/decisions/pn/pn-008-the-panic-sequence-gives-the-hardware-watchdog-one-93a34553").docListItem()

        DocLink(title: "PN-009", destination: "doc:tarwin/decisions/pn/pn-009-a-second-cpu-that-panics-while-a-panic-db8be015").docListItem()

        DocLink(title: "PN-010", destination: "doc:tarwin/decisions/pn/pn-010-a-panic-raised-on-the-owning-cpu-inside-e572a600").docListItem()

        DocLink(title: "PN-011", destination: "doc:tarwin/decisions/pn/pn-011-the-reboot-after-a-panic-is-always-a-b4803e7d").docListItem()

        DocLink(title: "PN-012", destination: "doc:tarwin/decisions/pn/pn-012-debug-images-write-the-full-kernel-dump-after-b471404f").docListItem()

        DocLink(title: "PN-013", destination: "doc:tarwin/decisions/pn/pn-013-backtraces-follow-frame-records-only-inside-the-stack-6449e4b8").docListItem()

        DocLink(title: "PN-014", destination: "doc:tarwin/decisions/pn/pn-014-lockup-detection-uses-two-per-cpu-heartbeats-each-dc5dfba4").docListItem()

        DocLink(title: "PN-015", destination: "doc:tarwin/decisions/pn/pn-015-a-cpu-that-is-offline-or-idle-with-06e450c1").docListItem()

        DocLink(title: "PN-016", destination: "doc:tarwin/decisions/pn/pn-016-in-debug-images-a-lockup-is-reported-once-c5d3c0f1").docListItem()

        DocLink(title: "PN-017", destination: "doc:tarwin/decisions/pn/pn-017-the-hardware-watchdog-is-serviced-by-a-kernel-025a1922").docListItem()

        DocLink(title: "PN-018", destination: "doc:tarwin/decisions/pn/pn-018-the-watchdog-timeout-must-exceed-the-hard-lockup-61da3a95").docListItem()

        DocLink(title: "PN-019", destination: "doc:tarwin/decisions/pn/pn-019-the-watchdog-is-stopped-for-suspend-and-restarted-a84389ee").docListItem()

        DocLink(title: "PN-020", destination: "doc:tarwin/decisions/pn/pn-020-the-kernel-keeps-a-fixed-table-of-system-6c1119c9").docListItem()

        DocLink(title: "PN-021", destination: "doc:tarwin/decisions/pn/pn-021-the-recovery-powers-of-30-3-exist-only-ea19339b").docListItem()

        DocLink(title: "PN-022", destination: "doc:tarwin/decisions/pn/pn-022-repair-re-verifies-a-slot-s-existing-boot-85890513").docListItem()

        DocLink(title: "PN-023", destination: "doc:tarwin/decisions/pn/pn-023-erase-requires-the-secure-element-s-confirmation-of-1a94a86d").docListItem()

        DocLink(title: "PN-024", destination: "doc:tarwin/decisions/pn/pn-024-diagnostics-export-covers-the-panic-record-the-measurement-bfb777a0").docListItem()

        DocLink(title: "PN-025", destination: "doc:tarwin/decisions/pn/pn-025-the-x64-chipset-watchdog-is-driven-from-the-c8068488").docListItem()

        DocLink(title: "PN-026", destination: "doc:tarwin/decisions/pn/pn-026-the-chipset-watchdog-reports-once-per-boot-whether-47461d15").docListItem()

        DocLink(title: "PN-027", destination: "doc:tarwin/decisions/pn/pn-027-the-arm-generic-watchdog-is-driven-with-its-148294b7").docListItem()

        DocLink(title: "PN-028", destination: "doc:tarwin/decisions/pn/pn-028-the-soc-s-watchdog-is-the-synopsys-designware-7804c5f5").docListItem()

        DocLink(title: "PN-029", destination: "doc:tarwin/decisions/pn/pn-029-lockupdetector-timerinterrupt-is-the-single-entry-a-cpu-a44e5a84").docListItem()

        DocLink(title: "PN-030", destination: "doc:tarwin/decisions/pn/pn-030-where-interrupts-are-masked-by-priority-aarch64-pseudo-0a7772e9").docListItem()

        DocLink(title: "PN-031", destination: "doc:tarwin/decisions/pn/pn-031-the-panic-record-s-per-cpu-register-section-82e10c41").docListItem()

        DocLink(title: "PN-032", destination: "doc:tarwin/decisions/pn/pn-032-every-function-of-tarwinpanic-and-tarwinpanicentry-is-2eeea2c5").docListItem()

        DocLink(title: "PN-033", destination: "doc:tarwin/decisions/pn/pn-033-the-linked-kernel-s-panic-entries-are-a-bc177caa").docListItem()

        DocLink(title: "PN-034", destination: "doc:tarwin/decisions/pn/pn-034-a-kernel-frame-whose-stack-guard-changed-25-a37947c3").docListItem()

        DocLink(title: "PN-035", destination: "doc:tarwin/decisions/pn/pn-035-a-watchdog-action-table-whose-longest-timeout-its-dfbcc0b4").docListItem()

        DocLink(title: "PN-036", destination: "doc:tarwin/decisions/pn/pn-036-the-panic-sequence-the-lockup-detector-and-the-57ae0150").docListItem()

        DocLink(title: "PN-037", destination: "doc:tarwin/decisions/pn/pn-037-tarwinpanic-holds-no-driver-for-the-firmware-s-bb59d8a6").docListItem()

        DocLink(title: "PN-038", destination: "doc:tarwin/decisions/pn/pn-038-a-composition-fills-the-panic-record-s-tails-37846afe").docListItem()

        DocLink(title: "PN-039", destination: "doc:tarwin/decisions/pn/pn-039-what-pn-031-and-pn-038-ask-of-d383aba1").docListItem()

        DocLink(title: "PN-040", destination: "doc:tarwin/decisions/pn/pn-040-the-x64-live-probe-is-the-firmware-of-2822412d").docListItem()

        DocLink(title: "PN-041", destination: "doc:tarwin/decisions/pn/pn-041-the-rv64-live-probe-runs-in-supervisor-mode-838f3d9c").docListItem()

        DocLink(title: "PN-042", destination: "doc:tarwin/decisions/pn/pn-042-what-turns-a-port-s-saved-kernel-fault-2ecde5df").docListItem()

        DocLink(title: "PN-043", destination: "doc:tarwin/decisions/pn/pn-043-the-cause-of-a-kernel-fault-the-syndrome-052dde33").docListItem()

        DocLink(title: "PN-044", destination: "doc:tarwin/decisions/pn/pn-044-30-3-s-operations-are-code-in-the-798844bf").docListItem()

        DocLink(title: "PN-045", destination: "doc:tarwin/decisions/pn/pn-045-repair-verifies-before-it-writes-and-writes-only-6cb7193f").docListItem()

        DocLink(title: "PN-046", destination: "doc:tarwin/decisions/pn/pn-046-a-repaired-slot-becomes-the-active-slot-unconfirmed-2dc4acba").docListItem()

        DocLink(title: "PN-047", destination: "doc:tarwin/decisions/pn/pn-047-erasedevice-passes-the-credential-bytes-to-the-secure-1f23a854").docListItem()

        DocLink(title: "PN-048", destination: "doc:tarwin/decisions/pn/pn-048-exportdiagnostics-offers-each-artifact-of-pn-024-the-083bac6d").docListItem()

        DocLink(title: "PN-049", destination: "doc:tarwin/decisions/pn/pn-049-restoreslot-runs-tarwin-update-s-train-based-restoration-7c54c250").docListItem()

        DocLink(title: "PN-050", destination: "doc:tarwin/decisions/pn/pn-050-both-slots-is-one-operation-recoverslots-resumable-through-876bb073").docListItem()

        DocLink(title: "PN-051", destination: "doc:tarwin/decisions/pn/pn-051-the-live-probe-asks-each-machine-s-watchdog-cd4132f9").docListItem()

        DocLink(title: "PN-052", destination: "doc:tarwin/decisions/pn/pn-052-bootdiagnosticsource-is-diagnosticsource-for-a-device-909a9f48").docListItem()

        DocLink(title: "PN-053", destination: "doc:tarwin/decisions/pn/pn-053-the-spec-says-what-the-recovery-boot-set-27a6cdb3").docListItem()

        DocLink(title: "PN-054", destination: "doc:tarwin/decisions/pn/pn-054-the-host-s-end-of-the-recovery-link-6fed6d86").docListItem()

        DocLink(title: "PN-055", destination: "doc:tarwin/decisions/pn/pn-055-the-recovery-module-s-embedded-swift-gate-recovery-29144435").docListItem()

        DocLink(title: "PN-056", destination: "doc:tarwin/decisions/pn/pn-056-the-spec-names-no-transport-for-the-recovery-8e487562").docListItem()

        DocLink(title: "PN-057", destination: "doc:tarwin/decisions/pn/pn-057-the-recovery-program-is-run-as-a-kernel-8fe00eb7").docListItem()

        DocLink(title: "PN-058", destination: "doc:tarwin/decisions/pn/pn-058-tarwin-update-publishes-a-train-in-editions-a-e1225c46").docListItem()

        DocLink(title: "PN-059", destination: "doc:tarwin/decisions/pn/pn-059-a-recovery-boot-set-6-5-rule-4-3baa8634").docListItem()

        DocLink(title: "PN-060", destination: "doc:tarwin/decisions/pn/pn-060-the-recovery-boot-set-has-an-rv64-entry-55cda749").docListItem()

        DocLink(title: "PN-061", destination: "doc:tarwin/decisions/pn/pn-061-a-train-download-refused-because-a-built-in-b4fc1c05").docListItem()

        DocLink(title: "PN-062", destination: "doc:tarwin/decisions/pn/pn-062-tarwinwatchdogentry-is-the-linked-kernel-form-of-the-5ef6e22c").docListItem()

        DocLink(title: "PN-063", destination: "doc:tarwin/decisions/pn/pn-063-the-live-panic-probe-drives-the-watchdog-machinery-85a3e4db").docListItem()

        DocLink(title: "PN-064", destination: "doc:tarwin/decisions/pn/pn-064-tarwin-watchdog-timer-interrupt-and-tarwin-watchdog-hard-ede03ef9").docListItem()

        DocLink(title: "PN-065", destination: "doc:tarwin/decisions/pn/pn-065-lockup-detection-is-installed-whether-or-not-the-d87ecefe").docListItem()

        DocLink(title: "PN-066", destination: "doc:tarwin/decisions/pn/pn-066-the-x64-live-recovery-probe-is-the-firmware-fd465763").docListItem()

        DocLink(title: "PN-068", destination: "doc:tarwin/decisions/pn/pn-068-readpanicevidence-is-the-panic-record-s-one-no-97e4d2de").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
