import DocKit

/// Index of the systems portion of the Tarwin specification audit.
///
/// This shard index is local to the §19–§35 conversion; the central documentation index is owned separately.
/// Section statuses, catalogue links and status census metadata are regenerated mechanically by `convert-systems-spec-audit`.
@DocPage(title: "Tarwin specification audit — systems", path: "tarwin/spec-audit/systems")
enum SystemsSpecAuditIndex {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        This index covers the system-service sections of the rolling specification audit: device access, storage, networking, GPU and accelerator support, virtualization, security, power, observability, update and recovery, LibTessera, limits, versioning, conformance and diagnostics. Each page preserves the source ledger entry order, hard-wrapped evidence lines, list nesting, mechanism, partial or gap status, evidence citations and every unresolved gap. The seventeen section catalogue entries below are validated DocKit links whose visible text retains the exact section title, status and canonical path.
        """#)

        DocText("Conversion contract").docHeading(1).tocID("conversion-contract")

        DocText(#"""
        Each of §19–§35 is one page. The page title carries the source section title and status; a separate leading status node keeps that state visible before the fidelity note. The ledger body then follows in source order. No requirement audit, mechanism assessment, partial-mechanism assessment, gap assessment, evidence citation or unresolved gap is summarised, reordered or omitted.
        """#)

        DocText(#"""
        The conversion invariant is line exact after only the structural flat-DocKit transformations documented on every page: markdown list indentation and dash markers become typed DocKit list levels, and parent-continuation indentation becomes `audit-continuation-level` metadata, while every inline code span, emphasis delimiter, link label and link target remains exact markdown source inside `DocMarkdown` nodes. Hard-wrapped evidence lines and uninterrupted continuation indentation are retained inside the nodes; blank markdown lines remain layout separators rather than content.
        """#)

        DocText(#"""
        A refresh of this shard is complete only when every nonblank transformed ledger line equals the corresponding payload line exactly and in order for all seventeen pages, every ledger bullet carries the correct typed DocKit list level and every page parses as Swift. The leading status node of every audit page carries machine-readable `audit-status` metadata, the fidelity note carries exact source-span metadata and an `audit-source-sha256` digest, every ledger bullet carries zero-based `audit-list-level` metadata beside its one-based typed DocKit list level, and every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. This contract is deliberately mechanical so later audit folds can be checked without reinterpreting the evidence ledger.
        """#)

        DocText("Reading the ledger").docHeading(1).tocID("reading-the-ledger")

        DocText(#"""
        In this conversion the systems ledger has three Mechanism sections (§26, §29 and §33), thirteen Partial sections and one Gap section (§34). A Mechanism status is not release acceptance: it means the section's rules exist as package code with host tests, while no linked kernel runs them on a target.
        """#)
            .docAttribute("audit-mechanism-sections", "26,29,33")
            .docAttribute("audit-partial-sections", "19,20,21,22,23,24,25,27,28,30,31,32,35")
            .docAttribute("audit-gap-sections", "34")

        DocText(#"""
        Within each page every source bullet starts a `DocMarkdown` payload node in source scan order. Top-level audit entries have zero-based audit level `0` and typed DocKit list level `1`; first-level and second-level nested rows use audit levels `1` and `2` with typed list levels `2` and `3`. When a parent bullet resumes after nested rows, that resumed continuation block is a separate unlisted markdown node carrying `audit-continuation-level` metadata, so its parent relationship remains structural evidence without being misread as a new list item or normalised away as whitespace. Every one-based `audit-node-index` follows that source scan order and every `audit-node-source-lines` span points back to the bounding rolling-ledger lines, including continuation blocks. A `Gap` statement remains unresolved unless the same or a later ledger entry explicitly records its closure or supersedes the earlier assessment.
        """#)

        DocText("Audit pages").docHeading(1).tocID("audit-pages")

        DocLink(
            title: "§19 Device access and the kernel side of DeviceKit — Partial. DocKit path `tarwin/spec-audit/systems/19-device-access-and-the-kernel-side-of-devicekit`.",
            destination: "doc:tarwin/spec-audit/systems/19-device-access-and-the-kernel-side-of-devicekit"
        )

        DocLink(
            title: "§20 Storage — Partial. DocKit path `tarwin/spec-audit/systems/20-storage`.",
            destination: "doc:tarwin/spec-audit/systems/20-storage"
        )

        DocLink(
            title: "§21 Networking — Partial. DocKit path `tarwin/spec-audit/systems/21-networking`.",
            destination: "doc:tarwin/spec-audit/systems/21-networking"
        )

        DocLink(
            title: "§22 GPU and accelerator support — Partial. DocKit path `tarwin/spec-audit/systems/22-gpu-and-accelerator-support`.",
            destination: "doc:tarwin/spec-audit/systems/22-gpu-and-accelerator-support"
        )

        DocLink(
            title: "§23 The hypervisor — Partial. DocKit path `tarwin/spec-audit/systems/23-the-hypervisor`.",
            destination: "doc:tarwin/spec-audit/systems/23-the-hypervisor"
        )

        DocLink(
            title: "§24 The reference virtual machine monitor — Partial. DocKit path `tarwin/spec-audit/systems/24-the-reference-virtual-machine-monitor`.",
            destination: "doc:tarwin/spec-audit/systems/24-the-reference-virtual-machine-monitor"
        )

        DocLink(
            title: "§25 Security — Partial. DocKit path `tarwin/spec-audit/systems/25-security`.",
            destination: "doc:tarwin/spec-audit/systems/25-security"
        )

        DocLink(
            title: "§26 Power and thermal management — Mechanism. DocKit path `tarwin/spec-audit/systems/26-power-and-thermal-management`.",
            destination: "doc:tarwin/spec-audit/systems/26-power-and-thermal-management"
        )

        DocLink(
            title: "§27 Probes — Partial. DocKit path `tarwin/spec-audit/systems/27-probes`.",
            destination: "doc:tarwin/spec-audit/systems/27-probes"
        )

        DocLink(
            title: "§28 Observability and debugging — Partial. DocKit path `tarwin/spec-audit/systems/28-observability-and-debugging`.",
            destination: "doc:tarwin/spec-audit/systems/28-observability-and-debugging"
        )

        DocLink(
            title: "§29 Updates and soft reboot — Mechanism. DocKit path `tarwin/spec-audit/systems/29-updates-and-soft-reboot`.",
            destination: "doc:tarwin/spec-audit/systems/29-updates-and-soft-reboot"
        )

        DocLink(
            title: "§30 Panics, watchdogs and recovery — Partial. DocKit path `tarwin/spec-audit/systems/30-panics-watchdogs-and-recovery`.",
            destination: "doc:tarwin/spec-audit/systems/30-panics-watchdogs-and-recovery"
        )

        DocLink(
            title: "§31 LibTessera on Tarwin — Partial. DocKit path `tarwin/spec-audit/systems/31-libtessera-on-tarwin`.",
            destination: "doc:tarwin/spec-audit/systems/31-libtessera-on-tarwin"
        )

        DocLink(
            title: "§32 Limits — Partial. DocKit path `tarwin/spec-audit/systems/32-limits`.",
            destination: "doc:tarwin/spec-audit/systems/32-limits"
        )

        DocLink(
            title: "§33 Versioning — Mechanism. DocKit path `tarwin/spec-audit/systems/33-versioning`.",
            destination: "doc:tarwin/spec-audit/systems/33-versioning"
        )

        DocLink(
            title: "§34 Conformance and performance — Gap. DocKit path `tarwin/spec-audit/systems/34-conformance-and-performance`.",
            destination: "doc:tarwin/spec-audit/systems/34-conformance-and-performance"
        )

        DocLink(
            title: "§35 Diagnostics — Partial. DocKit path `tarwin/spec-audit/systems/35-diagnostics`.",
            destination: "doc:tarwin/spec-audit/systems/35-diagnostics"
        )

        DocText("Conversion verification").docHeading(1).tocID("conversion-verification")

        DocLink(
            title: "Tarwin systems specification audit verification. DocKit path `tarwin/spec-audit/systems/conversion-verification`.",
            destination: "doc:tarwin/spec-audit/systems/conversion-verification"
        )

    }
}
