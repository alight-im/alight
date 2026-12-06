import DocKit

/// Specification audit for §35, Diagnostics. Status: Partial.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 35658–35707.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§35 Diagnostics — Partial", path: "tarwin/spec-audit/systems/35-diagnostics")
enum Section35DiagnosticsAudit {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Partial")
            .docAttribute("audit-status", "partial")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs; parent continuation indentation is structural metadata rather than whitespace that extraction can normalise away. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 35658–35707. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "35658-35707")
            .docAttribute("audit-source-sha256", "d89e51ce69fcacbe0da5c3e0291acb4208c62af49d132ee0305bcf054bc165f9")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Folded at 13568 (the change of 13372, OB-089; read, not run): boot
          diagnostics are now constructed where the boot package's semantic evidence
          exists, in `tarwin-trace/observe/Sources/TarwinObserveSites/BootDiagnostics.swift`.
          Boot-set errors 1 and 2 become TARWIN-B0001/B0002 with their security
          version or rollback floor as detail; ordinary fallback is TARWIN-B0003
          only outside recovery, with a valid active slot, the other slot selected
          and exactly zero unconfirmed tries; a missing mandatory startup feature
          becomes TARWIN-B0004 with the boot package's feature number. Successful
          outcomes answer no report. This removes parallel diagnostic-policy copies,
          but no boot path or logger composition yet emits the reports on a target.
          No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "35660-35670")

        DocMarkdown(#"""
        Every code is catalogued with its response
          (`conformance/Sources/Acceptance/DiagnosticDefinitions.swift`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "35672-35673")

        DocMarkdown(#"""
        Run-time reporting of a code with its subject and detail through the
          kernel log ring, including `TARWIN-D0002`'s cause:
          `tarwin-trace/Sources/TarwinTrace/DiagnosticReport.swift`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "35674-35676")

        DocMarkdown(#"""
        `TARWIN-K0001` and `TARWIN-K0003` are produced by `tarwin-kernel-check`
          (`kcore/Sources/tarwin-kernel-check/main.swift`, see §8), run on the
          packages §8 lists and not on the linked kernel image. `TARWIN-K0002`: the
          per-architecture stack-depth tools, likewise not run on the linked image.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "35677-35680")

        DocMarkdown(#"""
        `TARWIN-B0001` to `-B0004` are raised and printed by `tarboot` (see §6).
          `TARWIN-P` codes: the causes are defined in
          `tarwin-panic/Sources/TarwinPanic/PanicCause.swift`, but the linked
          kernel raises none (it halts; see §30).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "35681-35684")

        DocMarkdown(#"""
        Gap: `TARWIN-D0001` to `-D0003` appear almost only in the catalogue: the device
          paths do not yet call the report.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "35685-35686")

        DocMarkdown(#"""
        Reports from the detecting packages' own values, logged through
          `KernelLog`: `tarwin-trace/observe/Sources/TarwinObserveSites/Diagnostics.swift`
          (`DeviceDiagnostic` to `TARWIN-D0001`, `-D0002` with cause and `-D0003`;
          `DispatchResult.terminateBadOrigin` to `TARWIN-S0001`; `PanicCause` to its
          `TARWIN-P` code; OB-046). **Gap:** no booted image constructs a
          `KernelLog`, so the trap path, the device restart path and the panic path
          do not call these yet. `TARWIN-S0002`, `-S0003`, `-S0004`, `-S0010` and
          `-H0001` are reported from the security, memory and hypervisor packages'
          outcomes in
          `tarwin-trace/observe/Sources/TarwinObserveSites/SecurityDiagnostics.swift`
          (OB-049), with the same gap: the page-in, mapping, entitlement, jetsam
          and hypervisor paths of a booted image do not call them.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "35687-35698")

        DocMarkdown(#"""
        Read at 2464, **Gap:** this holds for every run-time code, not only the
          `D` ones. `TarwinDiagnosticReport` and `KernelLogProducer.report`
          (`tarwin-trace/Sources/TarwinTrace/DiagnosticReport.swift:33`, `:133`)
          are constructed and called only in tests. The outcomes exist where the
          rules are (`terminateBadOrigin` for `TARWIN-S0001`,
          `tarwin-syscall/Sources/TarwinSyscall/Dispatch.swift:31`; the DMA fault
          cause for `TARWIN-D0003`,
          `tarwin-device/Sources/TarwinDevice/DriverRestart.swift:35`), but no
          `TARWIN-S`, `-D` or `-H` code reaches the kernel log from them.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "35699-35707")

    }
}
