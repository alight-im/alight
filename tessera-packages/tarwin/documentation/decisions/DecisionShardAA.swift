import DocKit

/// Navigation for the `AA` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "AA decision shard", path: "tarwin/decisions/shards/aa")
enum DecisionShardAA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("AA decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 76 Tarwin implementation decision pages whose identifier prefix is AA.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "AA-086", destination: "doc:tarwin/decisions/aa/aa-086-aarch64-data-cache-maintenance-derives-its-line-stride-445db942").docListItem()

        DocLink(title: "AA-075", destination: "doc:tarwin/decisions/aa/aa-075-the-layer-zero-aarch64-package-owns-the-exact-9857496d").docListItem()

        DocLink(title: "AA-001", destination: "doc:tarwin/decisions/aa/aa-001-aarch64-machine-contexts-are-640-bytes-callee-owned-3914c67a").docListItem()

        DocLink(title: "AA-002", destination: "doc:tarwin/decisions/aa/aa-002-aarch64-dispatch-uses-a-bounded-noncopyable-trap-frame-7edbbf21").docListItem()

        DocLink(title: "AA-009", destination: "doc:tarwin/decisions/aa/aa-009-machine-wide-aarch64-cpu-admission-is-a-fixed-55488346").docListItem()

        DocLink(title: "AA-010", destination: "doc:tarwin/decisions/aa/aa-010-an-aarch64-kernel-thread-stack-is-validated-as-f00fbcf7").docListItem()

        DocLink(title: "AA-011", destination: "doc:tarwin/decisions/aa/aa-011-user-gcspr-el0-is-part-of-every-aarch64-8de55ab9").docListItem()

        DocLink(title: "AA-012", destination: "doc:tarwin/decisions/aa/aa-012-ttbr0-user-root-publication-carries-the-machine-wide-e8934051").docListItem()

        DocLink(title: "AA-013", destination: "doc:tarwin/decisions/aa/aa-013-an-aarch64-per-cpu-exception-stack-is-validated-bcd89bc8").docListItem()

        DocLink(title: "AA-014", destination: "doc:tarwin/decisions/aa/aa-014-host-aarch64-deadlines-use-the-el2-physical-timer-2b5520ed").docListItem()

        DocLink(title: "AA-015", destination: "doc:tarwin/decisions/aa/aa-015-aarch64-watchdog-and-profiling-pseudo-nmis-use-gic-06dc14e9").docListItem()

        DocLink(title: "AA-016", destination: "doc:tarwin/decisions/aa/aa-016-bulk-aarch64-user-copies-use-ldtr-sttr-for-17fff288").docListItem()

        DocLink(title: "AA-017", destination: "doc:tarwin/decisions/aa/aa-017-the-aarch64-kernel-entry-shim-treats-interrupts-masked-3b6b88fd").docListItem()

        DocLink(title: "AA-018", destination: "doc:tarwin/decisions/aa/aa-018-psci-secondary-cpu-entry-uses-x0-as-the-d642d5cb").docListItem()

        DocLink(title: "AA-019", destination: "doc:tarwin/decisions/aa/aa-019-psci-cpu-arguments-are-affinity-ids-formed-only-48066a71").docListItem()

        DocLink(title: "AA-020", destination: "doc:tarwin/decisions/aa/aa-020-tarwin-s-el2-0-stage-one-translation-control-02831a8c").docListItem()

        DocLink(title: "AA-021", destination: "doc:tarwin/decisions/aa/aa-021-the-preferred-aarch64-user-root-switch-is-the-4a8b502d").docListItem()

        DocLink(title: "AA-022", destination: "doc:tarwin/decisions/aa/aa-022-kernel-pointer-authentication-keys-are-a-single-machine-f2e4c6cc").docListItem()

        DocLink(title: "AA-023", destination: "doc:tarwin/decisions/aa/aa-023-the-6-7-control-flow-integrity-enablement-in-a0ce3e52").docListItem()

        DocLink(title: "AA-024", destination: "doc:tarwin/decisions/aa/aa-024-the-secondary-cpu-handoff-word-at-offset-16-f72d18cd").docListItem()

        DocLink(title: "AA-025", destination: "doc:tarwin/decisions/aa/aa-025-aarch64-group-1-interrupts-use-icc-ctlr-el1-0eae42dc").docListItem()

        DocLink(title: "AA-026", destination: "doc:tarwin/decisions/aa/aa-026-aarch64-large-page-publication-in-an-unpublished-stage-1bc4acf0").docListItem()

        DocLink(title: "AA-027", destination: "doc:tarwin/decisions/aa/aa-027-aarch64-process-boundary-context-switches-use-dedicated-6c8d0bb3").docListItem()

        DocLink(title: "AA-028", destination: "doc:tarwin/decisions/aa/aa-028-kernel-mode-aarch64-execution-sets-pstate-ssbs-in-38200b8e").docListItem()

        DocLink(title: "AA-029", destination: "doc:tarwin/decisions/aa/aa-029-a-physical-lpi-configuration-table-is-indexed-by-09e7546c").docListItem()

        DocLink(title: "AA-030", destination: "doc:tarwin/decisions/aa/aa-030-user-floating-point-sve-and-sme-lazy-access-20ab7f73").docListItem()

        DocLink(title: "AA-031", destination: "doc:tarwin/decisions/aa/aa-031-host-sve-sme-vector-lengths-are-programmed-through-8251d7cd").docListItem()

        DocLink(title: "AA-032", destination: "doc:tarwin/decisions/aa/aa-032-the-architecture-exposes-standalone-ordinary-floating-86e17a6c").docListItem()

        DocLink(title: "AA-033", destination: "doc:tarwin/decisions/aa/aa-033-on-aarch64-kcore-interrupt-masking-spin-locks-use-e9376d74").docListItem()

        DocLink(title: "AA-034", destination: "doc:tarwin/decisions/aa/aa-034-optional-feat-tlbirange-invalidation-is-a-machine-wide-2f7ecae4").docListItem()

        DocLink(title: "AA-035", destination: "doc:tarwin/decisions/aa/aa-035-superseded-by-aa-043-in-the-block-size-4ee4693d").docListItem()

        DocLink(title: "AA-036", destination: "doc:tarwin/decisions/aa/aa-036-an-aarch64-stage-one-invalidation-plan-carries-explicit-3d0ed9e4").docListItem()

        DocLink(title: "AA-037", destination: "doc:tarwin/decisions/aa/aa-037-local-aarch64-gic-cpu-interface-initialization-is-one-19b74075").docListItem()

        DocLink(title: "AA-038", destination: "doc:tarwin/decisions/aa/aa-038-its-command-composition-is-width-validated-against-the-254d0978").docListItem()

        DocLink(title: "AA-039", destination: "doc:tarwin/decisions/aa/aa-039-aarch64-exception-entry-applies-the-25-8-user-56755074").docListItem()

        DocLink(title: "AA-040", destination: "doc:tarwin/decisions/aa/aa-040-aarch64-kernel-ipis-are-gic-sgis-0-reschedule-2851679c").docListItem()

        DocLink(title: "AA-041", destination: "doc:tarwin/decisions/aa/aa-041-the-aarch64-tarwin-k0002-stack-depth-check-is-ba26e154").docListItem()

        DocLink(title: "AA-042", destination: "doc:tarwin/decisions/aa/aa-042-a-live-aarch64-stage-one-entry-is-replaced-9add061b").docListItem()

        DocLink(title: "AA-043", destination: "doc:tarwin/decisions/aa/aa-043-the-aarch64-kernel-direct-map-is-built-from-5abb2658").docListItem()

        DocLink(title: "AA-044", destination: "doc:tarwin/decisions/aa/aa-044-the-mmu-is-turned-on-by-one-assembly-994e2863").docListItem()

        DocLink(title: "AA-045", destination: "doc:tarwin/decisions/aa/aa-045-tarwin-stack-depth-aarch64-measures-compiled-swift-as-78b37312").docListItem()

        DocLink(title: "AA-046", destination: "doc:tarwin/decisions/aa/aa-046-aarch64-exceptions-run-on-the-per-cpu-exception-7cd870f0").docListItem()

        DocLink(title: "AA-047", destination: "doc:tarwin/decisions/aa/aa-047-armgicredistributormmio-assignprivatetogroup1-and-920fde37").docListItem()

        DocLink(title: "AA-048", destination: "doc:tarwin/decisions/aa/aa-048-the-aarch64-kernel-ipis-are-live-armgicredistributormmio-25ef7268").docListItem()

        DocLink(title: "AA-049", destination: "doc:tarwin/decisions/aa/aa-049-the-aarch64-msi-path-is-live-armgicredistributormmio-282c1332").docListItem()

        DocLink(title: "AA-050", destination: "doc:tarwin/decisions/aa/aa-050-aarch64-asids-are-assigned-by-kcore-contextidgenerations-4ca26f9e").docListItem()

        DocLink(title: "AA-051", destination: "doc:tarwin/decisions/aa/aa-051-tarwin-stack-depth-aarch64-certifies-a-whole-linked-49a4d3d9").docListItem()

        DocLink(title: "AA-052", destination: "doc:tarwin/decisions/aa/aa-052-the-aarch64-kernel-build-fails-on-tarwin-k0002-d1c3d887").docListItem()

        DocLink(title: "AA-053", destination: "doc:tarwin/decisions/aa/aa-053-armmemoryfault-slot-syndrome-faultaddress-exceptionlink-72de7ae2").docListItem()

        DocLink(title: "AA-054", destination: "doc:tarwin/decisions/aa/aa-054-the-linked-aarch64-kernel-refuses-a-machine-that-31fc1056").docListItem()

        DocLink(title: "AA-055", destination: "doc:tarwin/decisions/aa/aa-055-section-18-3-s-broadcast-invalidation-is-proved-64ed9ec6").docListItem()

        DocLink(title: "AA-056", destination: "doc:tarwin/decisions/aa/aa-056-aarch64-enters-firmware-idle-states-sections-12-7-a16ceb71").docListItem()

        DocLink(title: "AA-057", destination: "doc:tarwin/decisions/aa/aa-057-the-linked-kernel-takes-its-memory-routines-from-8c7fd289").docListItem()

        DocLink(title: "AA-058", destination: "doc:tarwin/decisions/aa/aa-058-every-kernel-half-stage-one-descriptor-of-the-583b5d46").docListItem()

        DocLink(title: "AA-059", destination: "doc:tarwin/decisions/aa/aa-059-the-feat-lpa2-stage-one-regime-is-armdescriptorformat-4d82ee1f").docListItem()

        DocLink(title: "AA-060", destination: "doc:tarwin/decisions/aa/aa-060-the-words-the-aarch64-entry-assembly-reads-through-5be9f9dd").docListItem()

        DocLink(title: "AA-061", destination: "doc:tarwin/decisions/aa/aa-061-the-linked-aarch64-kernel-is-compiled-with-mgeneral-9e923f29").docListItem()

        DocLink(title: "AA-062", destination: "doc:tarwin/decisions/aa/aa-062-the-aarch64-kernel-runs-on-guarded-control-stacks-07c64aa0").docListItem()

        DocLink(title: "AA-063", destination: "doc:tarwin/decisions/aa/aa-063-the-aarch64-half-of-the-kernel-floating-point-a7419e4c").docListItem()

        DocLink(title: "AA-064", destination: "doc:tarwin/decisions/aa/aa-064-the-aarch64-package-reads-what-firmware-says-about-278272f9").docListItem()

        DocLink(title: "AA-065", destination: "doc:tarwin/decisions/aa/aa-065-the-aarch64-package-has-the-platform-entropy-source-76d15204").docListItem()

        DocLink(title: "AA-066", destination: "doc:tarwin/decisions/aa/aa-066-the-aarch64-package-has-the-architecture-half-of-a2107943").docListItem()

        DocLink(title: "AA-067", destination: "doc:tarwin/decisions/aa/aa-067-a-replicated-aarch64-kernel-debug-session-uses-4f7c45dd").docListItem()

        DocLink(title: "AA-071", destination: "doc:tarwin/decisions/aa/aa-071-the-mte-probe-now-executes-allocation-tag-primitives-8e46c993").docListItem()

        DocLink(title: "AA-069", destination: "doc:tarwin/decisions/aa/aa-069-the-aarch64-mte-context-switch-execution-probe-is-96c244c5").docListItem()

        DocLink(title: "AA-070", destination: "doc:tarwin/decisions/aa/aa-070-armmachinecheckevent-joins-aarch64-exception-evidence-with-150cdcc0").docListItem()

        DocLink(title: "AA-072", destination: "doc:tarwin/decisions/aa/aa-072-gicr-typer-ppinum-encodes-the-number-of-implemented-3c7d33b8").docListItem()

        DocLink(title: "AA-073", destination: "doc:tarwin/decisions/aa/aa-073-gicd-typer2-decodes-gicv4-1-vpe-identifier-width-0e15b380").docListItem()

        DocLink(title: "AA-074", destination: "doc:tarwin/decisions/aa/aa-074-stage-two-tlb-invalidation-operands-take-the-virtual-431d62ed").docListItem()

        DocLink(title: "AA-079", destination: "doc:tarwin/decisions/aa/aa-079-kernel-stack-and-exception-topology-validators-take-the-cba680e1").docListItem()

        DocLink(title: "AA-078", destination: "doc:tarwin/decisions/aa/aa-078-the-aarch64-kernel-mmio-boundary-validates-only-width-772e250f").docListItem()

        DocLink(title: "AA-081", destination: "doc:tarwin/decisions/aa/aa-081-psci-suspend-bookkeeping-uses-the-transition-root-s-36bcec91").docListItem()

        DocLink(title: "AA-082", destination: "doc:tarwin/decisions/aa/aa-082-secondary-entry-handoff-validation-names-the-boot-bac58324").docListItem()

        DocLink(title: "AA-083", destination: "doc:tarwin/decisions/aa/aa-083-the-aarch64-mair-encoding-of-memorycachepolicy-is-index-9e1aadec").docListItem()

        DocLink(title: "AA-084", destination: "doc:tarwin/decisions/aa/aa-084-stage-two-aarch64-tlb-maintenance-has-leaf-exact-fee71765").docListItem()

        DocLink(title: "AA-085", destination: "doc:tarwin/decisions/aa/aa-085-written-instruction-cache-synchronization-on-aarch64-is-830183ac").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
