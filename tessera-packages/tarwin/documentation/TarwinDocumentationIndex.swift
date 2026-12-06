import DocKit

/// Root index of the Tarwin DocKit documentation tree and the ledger of the
/// markdown-to-DocKit conversion itself.
///
/// Every page under `tessera-packages/tarwin/documentation` is a `@DocPage`
/// Swift file, one file per page, sharded into one folder per subsystem so
/// parallel lanes produce disjoint Cairn merges. The original markdown under
/// `tessera-packages/tarwin/docs` remains canonical until the DocKit pipeline
/// renders this tree end-to-end; only then is the markdown deleted. Until
/// that point this index is the conversion-coverage tracker: each source
/// document is listed here with its conversion state, and the lane keeps
/// this ledger current in the same request as every conversion.
@DocPage(title: "Tarwin documentation", path: "tarwin")
enum TarwinDocumentationIndex {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        This directory is the documentation lane's canonical index for the Tarwin implementation. It separates three kinds of material that are easy to confuse:
        """#)

        DocText(#"""
        - `coverage.md` — the requirement-by-requirement evidence ledger. It records what exists, what the evidence does not prove and what remains before a requirement can be called implemented.
        """#)

        DocText(#"""
        - `decisions.md` — the implementation decision ledger. Entries record the exact mechanism chosen where the specification leaves a design choice, together with the reason and the tests that pin it.
        """#)

        DocText(#"""
        - `spec-audit.md` — the rolling audit of landed implementation evidence against the specification. It is a historical and current-state audit trail, not an operator guide.
        """#)

        DocText(#"""
        - `validation.md` — the operator guide for repeating boot, hosted user-mode, macOS integration, conformance and release-packaging validation without mistaking one evidence class for another.
        """#)

        DocText(#"""
        Package-owned specifications and wire formats remain beside their packages. In particular, the end-to-end boot harness owns its boot-validation contract and the generated boundary ledger `conformance/e2e/boundaries.tsv`; release packaging owns the release-packaging contract. This index links those documents rather than copying their detailed contracts. In the DocKit tree the contracts themselves are the boot-validation and release-packaging pages listed below, while `boundaries.tsv` remains generated harness data rather than documentation content.
        """#)

        DocText("Status discipline").docHeading(1).tocID("status-discipline")

        DocText(#"""
        Tarwin is still release-blocked. Hosted user-mode execution on macOS is real development evidence, but it is not native hardware acceptance and not a substitute for the reference-ISA conformance and performance gates. QEMU boots that stop at a recorded implementation boundary are evidence of the current boundary, not evidence that the rest of the chain works. A tool or emulator missing from a host produces missing harness evidence, not a passing result.
        """#)

        DocText(#"""
        When implementation behavior or validation harnesses change, update the relevant package document and the appropriate ledger in this directory in the same request. Do not edit `conformance/e2e/boundaries.tsv` by hand; it is rewritten only by the boot harness's recording mode when a boot boundary has actually moved.
        """#)

        DocText("Pages").docHeading(1).tocID("pages")

        DocText(#"""
        Tarwin validation, boot and hosted operation (`tarwin/validation`) — the operator guide: evidence classes, the boot matrix and platform integration gate, boot-chain interpretation, hosted user-mode Tarwin on macOS, macOS machine preparation, release packaging validation, minimum coherent validation for a change and the documentation update rules.
        """#)

        DocText(#"""
        End-to-end QEMU boot validation (`tarwin/boot/end-to-end-validation`) — the section 6 boot harness contract: boot-matrix operation, what runs on each architecture, the stage ladder, recorded boundary interpretation, machine requirements and host-package evidence.
        """#)

        DocText(#"""
        Tarwin release packaging validation (`tarwin/release-packaging`) — the release-packaging contract: publication validation, train package archives, end-to-end archive authentication, carried and bootable recovery media, complete release layouts, macOS transport archives and disk images, release bundles, metadata, catalogs, mirror staging and validation, served-mirror distribution gates, package reconstruction, output durability and the library surface.
        """#)

        DocText(#"""
        Tarwin 26.11.1 acceptance (`tarwin/validation/acceptance`) — the host-side lab controller and evidence-checker contract: reference inventory, collection and archive modes, exact machine-readable definitions, receipts, scoring, physical and QEMU evidence classes and the acceptance boundary.
        """#)

        DocText(#"""
        Tarwin malformed-input harnesses (`tarwin/validation/malformed-input-harnesses`) — the valid, tampered and arbitrary-byte input harnesses for loader, syscall, networking, file-system, update, boot and security surfaces, with the oracle each surface must satisfy.
        """#)

        DocText(#"""
        Conformance guest (`tarwin/validation/conformance-guest`) — the Embedded Swift QEMU-suite guest contract: firmware-configuration input, plan execution, framed serial transcript, power-off behavior, build commands and the per-suite guest checks.
        """#)

        DocText(#"""
        Hosted I/O acceptance: preflight and witnesses (`tarwin/validation/hosted-io-acceptance`) — the sandboxed hosted Tarwind preflight, ordered boot and measurement witnesses, media exclusion, authenticated data persistence and damaged-volume refusal evidence.
        """#)

        DocText(#"""
        Tarwin massive-scale conformance (`tarwin/validation/massive-scale-conformance`) — sustained-population conformance evidence for the section 32 limits across objects, handles, channels, rings, machine and hypervisor limits, ports, timers, threads, mappings, processes, memory objects, waits, connections, service calls, peer death and probes.
        """#)

        DocText(#"""
        HOSTED composition checks (`tarwin/validation/hosted-composition-checks`) — the hosted Tarwind composition suites and their evidence boundaries, with the explicit warning that hosted runs are not native acceptance.
        """#)

        DocText(#"""
        Hosted conformance execution (`tarwin/validation/hosted-conformance-execution`) — section 34.1 kernel conformance suites executed on fresh hosted machines, the evidence envelope that cannot be upgraded into native acceptance, capture layout, runner options, outcome vocabulary and host requirements.
        """#)

        DocText("Conversion coverage").docHeading(1).tocID("conversion-coverage")

        DocText(#"""
        This ledger tracks every markdown source of Tarwin documentation and its DocKit conversion state. States: `converted` means the page exists in this tree with the source's full content; `pending` means the source is not yet converted. The markdown originals are deleted only when the DocKit pipeline renders the converted tree end-to-end.
        """#)

        DocText(#"""
        `docs/README.md` — converted into this index page, `tarwin`. Conversion note: the source's markdown links are represented as named document references in prose because the flat DocKit core surface does not yet carry inline links; no source statement is intentionally dropped.
        """#)

        DocText(#"""
        `docs/validation.md` — converted to `validation/ValidationGuide.swift` as page `tarwin/validation`. Conversion note: markdown tables are unfolded into per-row labelled text nodes because the DocKit core table surface is not yet landed; markdown links keep their visible labels in prose because the flat surface does not yet carry inline links.
        """#)

        DocText(#"""
        `conformance/README.md` — converted to `validation/AcceptanceConformance.swift` as page `tarwin/validation/acceptance`. Conversion note: command examples and machine-readable row formats are code nodes, tables are unfolded into labelled rows and the visible text of links is preserved without markdown target syntax.
        """#)

        DocText(#"""
        `conformance/fuzz/README.md` — converted to `validation/MalformedInputHarnesses.swift` as page `tarwin/validation/malformed-input-harnesses`. Conversion note: the large target/surface/oracle tables are unfolded row by row with column labels rather than compressed.
        """#)

        DocText(#"""
        `conformance/guest/README.md` — converted to `validation/ConformanceGuest.swift` as page `tarwin/validation/conformance-guest`. Conversion note: build and check commands are code nodes, nested suite detail remains explicit ordered text and tables are unfolded row by row.
        """#)

        DocText(#"""
        `conformance/hosted-e2e/README.md` — converted to `validation/HostedIOAcceptance.swift` as page `tarwin/validation/hosted-io-acceptance`. Conversion note: command examples are code nodes and every preflight, witness and failure-boundary paragraph is carried over.
        """#)

        DocText(#"""
        `conformance/scale/README.md` — converted to `validation/MassiveScaleConformance.swift` as page `tarwin/validation/massive-scale-conformance`. Conversion note: the sustained-population table is unfolded row by row so every population and exactness requirement remains present.
        """#)

        DocText(#"""
        `conformance/tarwind-hosted/README.md` — converted to `validation/HostedCompositionChecks.swift` as page `tarwin/validation/hosted-composition-checks`. Conversion note: the hosted-case/suite table is unfolded row by row and the hosted-evidence warning is preserved.
        """#)

        DocText(#"""
        `tarwin-arch-hosted/conformance/README.md` — converted to `validation/HostedConformanceExecution.swift` as page `tarwin/validation/hosted-conformance-execution`. Conversion note: runner commands, capture formats, outcome tables and machine requirements are represented as code and flat text nodes without dropping their ordering.
        """#)

        DocText(#"""
        `conformance/e2e/README.md` — converted to `package-owned/EndToEndBootValidation.swift` as page `tarwin/boot/end-to-end-validation`. Conversion note: the stages table is unfolded into per-row text nodes because the DocKit core table surface is not yet landed; numbered and nested list structure is preserved as explicit flat text, indented command examples are code nodes and the generated boundary ledger `boundaries.tsv` remains harness data outside the documentation conversion.
        """#)

        DocText(#"""
        `packaging/README.md` — converted to `package-owned/ReleasePackaging.swift` as page `tarwin/release-packaging`. Conversion note: command blocks are code nodes, bullets remain explicit flat text and the library inventory is preserved in full rather than compressed into a summary.
        """#)

        DocText(#"""
        `docs/coverage.md` — pending. The requirement-by-requirement evidence ledger.
        """#)

        DocText(#"""
        `docs/decisions.md` — pending. The implementation decision ledger.
        """#)

        DocText(#"""
        `docs/spec-audit.md` — pending. The rolling audit of landed implementation evidence against the specification.
        """#)

        DocText(#"""
        Package-owned specifications and wire formats beside their packages — pending survey beyond the validation, end-to-end boot harness, hosted-conformance and release-packaging operator contracts converted here. Each remaining specification or wire-format document converts into its subsystem shard, one page per document.
        """#)
    }
}
