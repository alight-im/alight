import DocKit

/// Index of the systems portion of the Tarwin specification audit.
///
/// This shard index is local to the §19–§35 conversion; the central documentation index is owned separately.
@DocPage(title: "Tarwin specification audit — systems", path: "tarwin/spec-audit/systems")
enum SystemsSpecAuditIndex {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        This index covers the system-service sections of the rolling specification audit: device access, storage, networking, GPU and accelerator support, virtualization, security, power, observability, update and recovery, LibTessera, limits, versioning, conformance and diagnostics. Each page preserves the source ledger entry order, evidence citations, mechanism, partial or gap status and every unresolved gap.
        """#)

        DocText("Conversion contract").docHeading(1).tocID("conversion-contract")

        DocText(#"""
        Each of §19–§35 is one page. The page title carries the source section title and status; a separate leading status node keeps that state visible before the fidelity note. The ledger body then follows in source order. No requirement audit, mechanism assessment, partial-mechanism assessment, gap assessment, evidence citation or unresolved gap is summarised, reordered or omitted.
        """#)

        DocText(#"""
        The conversion invariant is line exact after the flat-DocKit transformations documented on every page: markdown emphasis delimiters are removed, markdown links are flattened to their visible label and target in prose, top-level dash list markers become `•`, first-level nested markers become `◦` and second-level nested markers become `▪`. Hard-wrapped evidence lines and indentation are retained inside the nodes; blank markdown lines remain layout separators rather than content.
        """#)

        DocText(#"""
        A refresh of this shard is complete only when every nonblank transformed ledger line equals the corresponding payload line exactly and in order for all seventeen pages, and every page parses as Swift. The leading status node of every audit page carries machine-readable `audit-status` metadata (`mechanism`, `partial` or `gap`), the fidelity note carries `audit-source-path` and `audit-source-lines` metadata matching the visible provenance, and every bullet payload node carries `audit-list-level` metadata recording its zero-based markdown nesting depth. The fidelity note also carries an `audit-source-sha256` digest of the exact inclusive markdown span, so auditors can detect input drift before comparing lines. Renderers may ignore those attributes; auditors can use them to detect drift without reparsing prose or inferring list structure after whitespace normalisation. This contract is deliberately mechanical so later audit folds can be checked without reinterpreting the evidence ledger.
        """#)

        DocText(#"""
        The shard-local verification procedure, exact checkpoint census and refresh discipline are recorded at `tarwin/spec-audit/systems/conversion-verification` — `spec-audit/systems/SystemsSpecAuditConversionVerification.swift`.
        """#)
            .docLink("tarwin/spec-audit/systems/conversion-verification")

        DocText("Reading the ledger").docHeading(1).tocID("reading-the-ledger")

        DocText(#"""
        In this conversion the systems ledger has three Mechanism sections (§26, §29 and §33), thirteen Partial sections and one Gap section (§34). A Mechanism status is not release acceptance: it means the section's rules exist as package code with host tests, while no linked kernel runs them on a target.
        """#)

        DocText(#"""
        Within each page every source bullet starts a payload node in source scan order. A top-level `•` node begins one audit ledger entry; nested `◦` and `▪` nodes are the evidence rows nested beneath it. Each of those bullet nodes carries `audit-list-level` metadata with values `0`, `1` or `2` respectively. When a parent bullet resumes after nested rows, that continuation block is a separate node without list-level metadata so list ownership remains exact. A `Gap` statement remains unresolved unless the same or a later ledger entry explicitly records its closure or supersedes the earlier assessment.
        """#)

        DocText("Audit pages").docHeading(1).tocID("audit-pages")

        DocText(#"""
        §19 Device access and the kernel side of DeviceKit — Partial. DocKit path `tarwin/spec-audit/systems/19-device-access-and-the-kernel-side-of-devicekit`.
        """#)
            .docLink("tarwin/spec-audit/systems/19-device-access-and-the-kernel-side-of-devicekit")

        DocText(#"""
        §20 Storage — Partial. DocKit path `tarwin/spec-audit/systems/20-storage`.
        """#)
            .docLink("tarwin/spec-audit/systems/20-storage")

        DocText(#"""
        §21 Networking — Partial. DocKit path `tarwin/spec-audit/systems/21-networking`.
        """#)
            .docLink("tarwin/spec-audit/systems/21-networking")

        DocText(#"""
        §22 GPU and accelerator support — Partial. DocKit path `tarwin/spec-audit/systems/22-gpu-and-accelerator-support`.
        """#)
            .docLink("tarwin/spec-audit/systems/22-gpu-and-accelerator-support")

        DocText(#"""
        §23 The hypervisor — Partial. DocKit path `tarwin/spec-audit/systems/23-the-hypervisor`.
        """#)
            .docLink("tarwin/spec-audit/systems/23-the-hypervisor")

        DocText(#"""
        §24 The reference virtual machine monitor — Partial. DocKit path `tarwin/spec-audit/systems/24-the-reference-virtual-machine-monitor`.
        """#)
            .docLink("tarwin/spec-audit/systems/24-the-reference-virtual-machine-monitor")

        DocText(#"""
        §25 Security — Partial. DocKit path `tarwin/spec-audit/systems/25-security`.
        """#)
            .docLink("tarwin/spec-audit/systems/25-security")

        DocText(#"""
        §26 Power and thermal management — Mechanism. DocKit path `tarwin/spec-audit/systems/26-power-and-thermal-management`.
        """#)
            .docLink("tarwin/spec-audit/systems/26-power-and-thermal-management")

        DocText(#"""
        §27 Probes — Partial. DocKit path `tarwin/spec-audit/systems/27-probes`.
        """#)
            .docLink("tarwin/spec-audit/systems/27-probes")

        DocText(#"""
        §28 Observability and debugging — Partial. DocKit path `tarwin/spec-audit/systems/28-observability-and-debugging`.
        """#)
            .docLink("tarwin/spec-audit/systems/28-observability-and-debugging")

        DocText(#"""
        §29 Updates and soft reboot — Mechanism. DocKit path `tarwin/spec-audit/systems/29-updates-and-soft-reboot`.
        """#)
            .docLink("tarwin/spec-audit/systems/29-updates-and-soft-reboot")

        DocText(#"""
        §30 Panics, watchdogs and recovery — Partial. DocKit path `tarwin/spec-audit/systems/30-panics-watchdogs-and-recovery`.
        """#)
            .docLink("tarwin/spec-audit/systems/30-panics-watchdogs-and-recovery")

        DocText(#"""
        §31 LibTessera on Tarwin — Partial. DocKit path `tarwin/spec-audit/systems/31-libtessera-on-tarwin`.
        """#)
            .docLink("tarwin/spec-audit/systems/31-libtessera-on-tarwin")

        DocText(#"""
        §32 Limits — Partial. DocKit path `tarwin/spec-audit/systems/32-limits`.
        """#)
            .docLink("tarwin/spec-audit/systems/32-limits")

        DocText(#"""
        §33 Versioning — Mechanism. DocKit path `tarwin/spec-audit/systems/33-versioning`.
        """#)
            .docLink("tarwin/spec-audit/systems/33-versioning")

        DocText(#"""
        §34 Conformance and performance — Gap. DocKit path `tarwin/spec-audit/systems/34-conformance-and-performance`.
        """#)
            .docLink("tarwin/spec-audit/systems/34-conformance-and-performance")

        DocText(#"""
        §35 Diagnostics — Partial. DocKit path `tarwin/spec-audit/systems/35-diagnostics`.
        """#)
            .docLink("tarwin/spec-audit/systems/35-diagnostics")

    }
}
