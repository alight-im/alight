import DocKit

/// Index of the foundation portion of the Tarwin specification audit.
///
/// This shard index is local to the §1–§18 conversion; the central documentation index is owned separately.
@DocPage(title: "Tarwin specification audit — foundation", path: "tarwin/spec-audit/foundation")
enum FoundationSpecAuditIndex {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        This index covers the foundation sections of the rolling specification audit: implementation rules and terminology, architecture, hardware admission, boot and image loading, the Swift kernel profile, objects and system calls, processes and scheduling, memory, synchronisation, inter-process communication, time, interrupts, exceptions and traps. Each page preserves the source ledger entry order, hard-wrapped evidence lines, list nesting, mechanism or partial-mechanism status, evidence citations and every unresolved gap. The eighteen section catalogue entries below are validated DocKit links whose visible text retains the exact section title, status and canonical path.
        """#)

        DocText("Conversion contract").docHeading(1).tocID("conversion-contract")

        DocText(#"""
        Each of §1–§18 is one page. The page title carries the source section title and status; a separate leading status node keeps that state visible before the fidelity note. The ledger body then follows in source order. Every payload node carries its one-based ordinal and exact markdown source-line span as metadata, so a rendered requirement, mechanism, partial mechanism, evidence citation or unresolved gap can be traced directly to the rolling ledger. No requirement audit, mechanism assessment, partial-mechanism assessment, evidence citation or unresolved gap is summarised, reordered or omitted.
        """#)

        DocText(#"""
        The conversion invariant is line exact after only the structural flat-DocKit transformation documented on every page: markdown list indentation and dash markers become typed DocKit list levels, while every inline code span, emphasis delimiter, link label and link target remains exact markdown source inside `DocMarkdown` nodes. Hard-wrapped evidence lines and uninterrupted continuation indentation are retained inside the nodes. When a parent bullet resumes after nested rows, the resumed block is a separate unlisted node; its minimum continuation indentation is encoded as `audit-continuation-level` metadata rather than payload text. Blank markdown lines remain layout separators rather than content.
        """#)

        DocText(#"""
        A refresh of this shard is complete only when every nonblank transformed ledger line equals the corresponding payload line exactly and in order for all eighteen pages, every payload node carries the correct ordinal and markdown line-span metadata, every ledger bullet carries the correct typed DocKit list level, every parent continuation block carries the correct continuation level and every page parses as Swift. This contract is deliberately mechanical so later audit folds can be checked without reinterpreting the evidence ledger.
        """#)

        DocText("Refresh verification").docHeading(1).tocID("refresh-verification")

        DocText(#"""
        A foundation refresh is accepted only when all of these checks pass together: the eighteen source headings map one-to-one to the eighteen page titles and statuses; each visible source span matches the heading boundaries in the markdown and its SHA-256 digest metadata recomputes exactly from the inclusive source span; every nonblank transformed ledger line equals the payload lines exactly and in order; no payload block is empty; structural list-marker and parent-continuation indentation encoding are the only textual rewrites; inline markdown remains exact; every typed DocKit list level agrees with its zero-based audit metadata; every parent continuation block carries its parent level; every payload node ordinal and source-line bounding span agrees with the markdown scan; every canonical DocKit path and the machine-readable status census agree with the section pages; the Swift parser accepts every page; the page bodies typecheck against the DocKit core once the source-only `@DocPage` extraction attribute is removed; the dockit compiler ingests the shard in strict mode without warnings; the extraction carries no diagnostics and its foundation page and flat-node census agree with the structural source census; and the extracted compact-wire payload preserves every payload node's text, provenance and list structure end to end. A count match alone is insufficient because it cannot detect reordered evidence, a gap moved into the wrong section or provenance copied from a stale ledger fold.
        """#)

        DocText(#"""
        The source span is visible on every audit page rather than only in a Swift comment, so the rendered page keeps its provenance after comments are stripped by documentation extraction. The markdown ledger remains canonical until the DocKit pipeline renders this tree end-to-end; conversion never deletes or rewrites it.
        """#)

        DocText(#"""
        The leading status node of every audit page carries machine-readable `audit-status` metadata (`informative`, `mechanism` or `partial`), and the fidelity note carries `audit-source-path`, `audit-source-lines` and `audit-source-sha256` metadata matching the visible provenance and recomputed input digest. Every payload node carries one-based `audit-node-index` metadata in page source scan order and `audit-node-source-lines` metadata naming its one-based inclusive markdown bounding span. Every ledger bullet node is a `DocMarkdown` node with a typed one-based DocKit list level and also carries `audit-list-level` metadata recording its zero-based markdown nesting depth: `0` for a top-level audit entry, `1` for a first-level nested row and `2` for a second-level nested row. A parent continuation block is unlisted and carries `audit-continuation-level` metadata recording the zero-based parent level it resumes. Renderers may ignore the redundant attributes; auditors can use them to detect drift without reparsing prose, and the structural encodings keep ordering, provenance and nesting recoverable even when a downstream extraction pipeline normalises either typed nodes or indentation.
        """#)

        DocText("Reading the ledger").docHeading(1).tocID("reading-the-ledger")

        DocText(#"""
        In this conversion the foundation ledger has two Informative sections (§2 and §3), nine Mechanism sections (§4, §7, §9, §10, §11, §12, §13, §15 and §16) and seven Partial sections (§1, §5, §6, §8, §14, §17 and §18). An Informative section supplies terminology or scope rather than implementable requirements; a Mechanism status is not release acceptance, only evidence that the section's rules exist as package code with host tests; a Partial status names unresolved implementation or evidence gaps.
        """#)
            .docAttribute("audit-informative-sections", "2,3")
            .docAttribute("audit-mechanism-sections", "4,7,9,10,11,12,13,15,16")
            .docAttribute("audit-partial-sections", "1,5,6,8,14,17,18")

        DocText(#"""
        Within each page every source bullet starts a `DocMarkdown` payload node in source scan order. Top-level audit entries have zero-based audit level `0` and typed DocKit list level `1`; first-level and second-level nested rows use audit levels `1` and `2` with typed list levels `2` and `3`. When a parent bullet resumes after nested rows, that resumed continuation block is a separate unlisted markdown node carrying `audit-continuation-level` metadata, so its parent relationship remains structural evidence without being misread as a new list item or normalised away as whitespace. Every one-based `audit-node-index` follows that source scan order and every `audit-node-source-lines` span points back to the bounding rolling-ledger lines, including continuation blocks. A `Gap` statement remains unresolved unless the same or a later ledger entry explicitly records its closure or supersedes the earlier assessment.
        """#)

        DocText("Audit pages").docHeading(1).tocID("audit-pages")

        DocLink(
            title: "§1 Status, scope and rules for implementers — Partial. DocKit path `tarwin/spec-audit/foundation/01-status-scope-and-rules`.",
            destination: "doc:tarwin/spec-audit/foundation/01-status-scope-and-rules"
        )

        DocLink(
            title: "§2 Terminology — Informative. DocKit path `tarwin/spec-audit/foundation/02-terminology`.",
            destination: "doc:tarwin/spec-audit/foundation/02-terminology"
        )

        DocLink(
            title: "§3 Goals, non-goals and related work — Informative. DocKit path `tarwin/spec-audit/foundation/03-goals-non-goals-and-related-work`.",
            destination: "doc:tarwin/spec-audit/foundation/03-goals-non-goals-and-related-work"
        )

        DocLink(
            title: "§4 Architecture — Mechanism. DocKit path `tarwin/spec-audit/foundation/04-architecture`.",
            destination: "doc:tarwin/spec-audit/foundation/04-architecture"
        )

        DocLink(
            title: "§5 Hardware requirements — Partial. DocKit path `tarwin/spec-audit/foundation/05-hardware-requirements`.",
            destination: "doc:tarwin/spec-audit/foundation/05-hardware-requirements"
        )

        DocLink(
            title: "§6 Boot — Partial. DocKit path `tarwin/spec-audit/foundation/06-boot`.",
            destination: "doc:tarwin/spec-audit/foundation/06-boot"
        )

        DocLink(
            title: "§7 Images and the loader — Mechanism. DocKit path `tarwin/spec-audit/foundation/07-images-and-the-loader`.",
            destination: "doc:tarwin/spec-audit/foundation/07-images-and-the-loader"
        )

        DocLink(
            title: "§8 The Swift kernel profile — Partial. DocKit path `tarwin/spec-audit/foundation/08-the-swift-kernel-profile`.",
            destination: "doc:tarwin/spec-audit/foundation/08-the-swift-kernel-profile"
        )

        DocLink(
            title: "§9 Objects, handles and rights — Mechanism. DocKit path `tarwin/spec-audit/foundation/09-objects-handles-and-rights`.",
            destination: "doc:tarwin/spec-audit/foundation/09-objects-handles-and-rights"
        )

        DocLink(
            title: "§10 System calls — Mechanism. DocKit path `tarwin/spec-audit/foundation/10-system-calls`.",
            destination: "doc:tarwin/spec-audit/foundation/10-system-calls"
        )

        DocLink(
            title: "§11 Processes, jobs and threads — Mechanism. DocKit path `tarwin/spec-audit/foundation/11-processes-jobs-and-threads`.",
            destination: "doc:tarwin/spec-audit/foundation/11-processes-jobs-and-threads"
        )

        DocLink(
            title: "§12 Scheduling — Mechanism. DocKit path `tarwin/spec-audit/foundation/12-scheduling`.",
            destination: "doc:tarwin/spec-audit/foundation/12-scheduling"
        )

        DocLink(
            title: "§13 Virtual memory — Mechanism. DocKit path `tarwin/spec-audit/foundation/13-virtual-memory`.",
            destination: "doc:tarwin/spec-audit/foundation/13-virtual-memory"
        )

        DocLink(
            title: "§14 Kernel memory allocation — Partial. DocKit path `tarwin/spec-audit/foundation/14-kernel-memory-allocation`.",
            destination: "doc:tarwin/spec-audit/foundation/14-kernel-memory-allocation"
        )

        DocLink(
            title: "§15 Synchronization — Mechanism. DocKit path `tarwin/spec-audit/foundation/15-synchronization`.",
            destination: "doc:tarwin/spec-audit/foundation/15-synchronization"
        )

        DocLink(
            title: "§16 Inter-process communication — Mechanism. DocKit path `tarwin/spec-audit/foundation/16-inter-process-communication`.",
            destination: "doc:tarwin/spec-audit/foundation/16-inter-process-communication"
        )

        DocLink(
            title: "§17 Time and timers — Partial. DocKit path `tarwin/spec-audit/foundation/17-time-and-timers`.",
            destination: "doc:tarwin/spec-audit/foundation/17-time-and-timers"
        )

        DocLink(
            title: "§18 Interrupts, exceptions and traps — Partial. DocKit path `tarwin/spec-audit/foundation/18-interrupts-exceptions-and-traps`.",
            destination: "doc:tarwin/spec-audit/foundation/18-interrupts-exceptions-and-traps"
        )

        DocText("Conversion verification").docHeading(1).tocID("conversion-verification")

        DocLink(
            title: "Tarwin foundation specification audit verification. DocKit path `tarwin/spec-audit/foundation/conversion-verification`. This shard-local page records the mechanical fidelity invariant, residue and provenance scans, parse and strict-extraction gates, checkpoint census and checkpoint result for §1–§18.",
            destination: "doc:tarwin/spec-audit/foundation/conversion-verification"
        )

    }
}
