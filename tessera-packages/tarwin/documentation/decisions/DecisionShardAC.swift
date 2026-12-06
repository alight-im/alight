import DocKit

/// Navigation for the `AC` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "AC decision shard", path: "tarwin/decisions/shards/ac")
enum DecisionShardAC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("AC decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 45 Tarwin implementation decision pages whose identifier prefix is AC.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "AC-001", destination: "doc:tarwin/decisions/ac/ac-001-block-on-any-missing-physical-reference-or-independent-dfea7f45").docListItem()

        DocLink(title: "AC-002", destination: "doc:tarwin/decisions/ac/ac-002-collection-plans-carry-a-controller-generated-serial-d0a7754b").docListItem()

        DocLink(title: "AC-003", destination: "doc:tarwin/decisions/ac/ac-003-the-conformance-units-are-microseconds-for-latency-except-2f7ac8a5").docListItem()

        DocLink(title: "AC-004", destination: "doc:tarwin/decisions/ac/ac-004-the-three-isa-qemu-matrix-is-a-sequential-80176858").docListItem()

        DocLink(title: "AC-005", destination: "doc:tarwin/decisions/ac/ac-005-qemu-suites-uses-a-three-architecture-inventory-qemu-fa6f0df0").docListItem()

        DocLink(title: "AC-006", destination: "doc:tarwin/decisions/ac/ac-006-tarwin-host-suites-wires-hosted-subsystem-development-6662ce0f").docListItem()

        DocLink(title: "AC-007", destination: "doc:tarwin/decisions/ac/ac-007-hosted-suite-evidence-treats-every-skipped-test-as-1ebe7391").docListItem()

        DocLink(title: "AC-008", destination: "doc:tarwin/decisions/ac/ac-008-the-freestanding-compile-gate-compiles-the-kernel-module-6057dea2").docListItem()

        DocLink(title: "AC-009", destination: "doc:tarwin/decisions/ac/ac-009-continuous-coverage-guided-fuzzing-is-evidenced-as-a-91aca362").docListItem()

        DocLink(title: "AC-010", destination: "doc:tarwin/decisions/ac/ac-010-capture-sha-256-digests-are-produced-by-the-0b9b210d").docListItem()

        DocLink(title: "AC-011", destination: "doc:tarwin/decisions/ac/ac-011-the-10-000-suspend-resume-conformance-case-uses-fc4758b6").docListItem()

        DocLink(title: "AC-012", destination: "doc:tarwin/decisions/ac/ac-012-every-32-limit-case-uses-a-strict-tarwin-cb888501").docListItem()

        DocLink(title: "AC-013", destination: "doc:tarwin/decisions/ac/ac-013-object-and-syscall-population-cases-use-strict-collection-ce78edab").docListItem()

        DocLink(title: "AC-014", destination: "doc:tarwin/decisions/ac/ac-014-the-hypervisor-bare-metal-cpu-bound-comparator-is-d54fc429").docListItem()

        DocLink(title: "AC-015", destination: "doc:tarwin/decisions/ac/ac-015-the-loader-relocations-conformance-case-uses-a-strict-e8e99a82").docListItem()

        DocLink(title: "AC-016", destination: "doc:tarwin/decisions/ac/ac-016-every-diagnostic-tarwin-conformance-case-uses-a-strict-cfb4fc77").docListItem()

        DocLink(title: "AC-017", destination: "doc:tarwin/decisions/ac/ac-017-acceptance-conformance-tests-read-the-normative-tarwin-md-89bb9088").docListItem()

        DocLink(title: "AC-018", destination: "doc:tarwin/decisions/ac/ac-018-lab-adapter-standard-output-and-standard-error-are-0b08cf8a").docListItem()

        DocLink(title: "AC-019", destination: "doc:tarwin/decisions/ac/ac-019-development-harness-catalogs-are-fail-closed-population-2a291c80").docListItem()

        DocLink(title: "AC-020", destination: "doc:tarwin/decisions/ac/ac-020-hard-latency-maxima-use-strict-collection-bound-tarwin-092e0636").docListItem()

        DocLink(title: "AC-021", destination: "doc:tarwin/decisions/ac/ac-021-scalar-reference-device-targets-stated-outside-the-34-1dd628ed").docListItem()

        DocLink(title: "AC-022", destination: "doc:tarwin/decisions/ac/ac-022-the-port-ring-continuous-fuzz-evaluator-lives-in-e6fd8971").docListItem()

        DocLink(title: "AC-023", destination: "doc:tarwin/decisions/ac/ac-023-the-central-freestanding-compile-gate-covers-kernel-5c70b9b9").docListItem()

        DocLink(title: "AC-024", destination: "doc:tarwin/decisions/ac/ac-024-the-qemu-suite-executor-is-a-conformance-owned-3f0d834c").docListItem()

        DocLink(title: "AC-025", destination: "doc:tarwin/decisions/ac/ac-025-the-conformance-guest-conformance-guest-is-the-image-402f0df9").docListItem()

        DocLink(title: "AC-026", destination: "doc:tarwin/decisions/ac/ac-026-the-guest-emits-a-frame-only-for-a-92df23f8").docListItem()

        DocLink(title: "AC-027", destination: "doc:tarwin/decisions/ac/ac-027-the-guest-measures-each-32-limit-instead-of-cfee81f0").docListItem()

        DocLink(title: "AC-028", destination: "doc:tarwin/decisions/ac/ac-028-numa-nodes-default-threads-per-process-and-mappings-3ef5fa9d").docListItem()

        DocLink(title: "AC-029", destination: "doc:tarwin/decisions/ac/ac-029-on-rv64-the-adapter-accepts-whole-lines-ahead-527256f3").docListItem()

        DocLink(title: "AC-030", destination: "doc:tarwin/decisions/ac/ac-030-the-guest-has-its-own-boundary-tag-heap-bc4ebcdd").docListItem()

        DocLink(title: "AC-031", destination: "doc:tarwin/decisions/ac/ac-031-the-guest-s-scheduling-cases-give-each-run-13a51fbd").docListItem()

        DocLink(title: "AC-032", destination: "doc:tarwin/decisions/ac/ac-032-the-guest-s-loader-and-code-signing-cases-69a9b22e").docListItem()

        DocLink(title: "AC-033", destination: "doc:tarwin/decisions/ac/ac-033-the-guest-s-trace-cases-trace-log-filter-c3772144").docListItem()

        DocLink(title: "AC-034", destination: "doc:tarwin/decisions/ac/ac-034-every-package-s-on-target-probe-tests-probe-d4cb79f4").docListItem()

        DocLink(title: "AC-035", destination: "doc:tarwin/decisions/ac/ac-035-the-acceptance-catalog-has-one-decision-tw-nnn-2ecbb46a").docListItem()

        DocLink(title: "AC-036", destination: "doc:tarwin/decisions/ac/ac-036-sched-preemption-critical-section-has-a-guest-case-f305788f").docListItem()

        DocLink(title: "AC-040", destination: "doc:tarwin/decisions/ac/ac-040-the-conformance-guest-s-system-calls-cases-syscall-9eb050c0").docListItem()

        DocLink(title: "AC-041", destination: "doc:tarwin/decisions/ac/ac-041-the-guest-s-system-calls-cases-also-compose-5d8873d8").docListItem()

        DocLink(title: "AC-042", destination: "doc:tarwin/decisions/ac/ac-042-the-guest-s-system-calls-cases-also-compose-1575371c").docListItem()

        DocLink(title: "AC-043", destination: "doc:tarwin/decisions/ac/ac-043-the-guest-s-system-calls-cases-also-compose-d214a558").docListItem()

        DocLink(title: "AC-044", destination: "doc:tarwin/decisions/ac/ac-044-the-guest-s-system-calls-cases-also-compose-ac661316").docListItem()

        DocLink(title: "AC-045", destination: "doc:tarwin/decisions/ac/ac-045-the-guest-s-system-calls-cases-also-compose-d513caa2").docListItem()

        DocLink(title: "AC-046", destination: "doc:tarwin/decisions/ac/ac-046-the-guest-s-system-calls-cases-also-compose-dda0a774").docListItem()

        DocLink(title: "AC-047", destination: "doc:tarwin/decisions/ac/ac-047-each-native-storage-conformance-case-storage-power-cut-d56341e0").docListItem()

        DocLink(title: "AC-048", destination: "doc:tarwin/decisions/ac/ac-048-the-conformance-guest-s-objects-and-ipc-behavior-80e1c76d").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
