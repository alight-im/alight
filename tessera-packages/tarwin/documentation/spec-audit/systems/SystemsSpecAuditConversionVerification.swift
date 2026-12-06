import DocKit

/// Verification contract and checkpoint census for the systems specification-audit conversion.
///
/// This page is shard-local conversion metadata. It does not alter the evidence ledger and does not replace the markdown source while that source remains canonical.
@DocPage(title: "Tarwin systems specification audit verification", path: "tarwin/spec-audit/systems/conversion-verification")
enum SystemsSpecAuditConversionVerification {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        This page records how the §19–§35 systems audit conversion is checked and the exact checkpoint census for that conversion. It is living shard metadata: a change to the systems markdown ledger or to any systems audit page must refresh the census and the checks in the same request.
        """#)

        DocText("Fidelity invariant").docHeading(1).tocID("fidelity-invariant")

        DocText(#"""
        The systems shard is faithfully converted only when five independent checks pass for every section page. First, every nonblank transformed markdown ledger line must equal the corresponding nonblank DocKit payload line exactly and in order. Second, every Swift source in the shard must parse as Swift. Third, the page bodies must typecheck against the DocKit core once the source-only `@DocPage` extraction attribute is removed. Fourth, the strict DocKit compiler extraction must produce one page at each declared canonical path with zero diagnostics. Fifth, the source-range, source-digest and status provenance must agree with the markdown heading and ledger body. Page scaffolding, the leading status node, section headings and blank layout lines are outside the payload comparison; no ledger content line is outside it.
        """#)

        DocText(#"""
        The payload comparison is deliberately mechanical. It does not judge whether an audit entry is current, whether evidence is strong or whether a gap has since been closed by implication. Those judgements belong to the rolling markdown ledger. The DocKit conversion must not summarise, reorder, repair or omit them.
        """#)

        DocText("Flat-document transformations").docHeading(1).tocID("flat-document-transformations")

        DocText(#"""
        The source section heading is represented by the page title and leading status node rather than repeated as ledger payload. Blank markdown lines become layout separation between DocKit nodes rather than content. Hard line wrapping and all remaining indentation are preserved inside the payload lines.
        """#)

        DocText(#"""
        Top-level markdown dash bullets become `•`, first-level nested dash bullets become `◦` and second-level nested dash bullets become `▪`. List nesting increments by exactly two spaces of indentation per level, the bullet marker is replaced in place and all indentation is preserved, so a top-level bullet starts with `•` at column zero, a first-level nested bullet carries two spaces before `◦` and a second-level nested bullet carries four spaces before `▪`. Each source bullet starts its own payload node in source scan order. When a parent bullet resumes after a nested list, that resumed continuation block is also a separate payload node so continuation lines remain with the bullet that owns them. Numbered rows inside a bullet remain numbered rows verbatim: their numbers carry the source ordering and are not rewritten as bullets.
        """#)

        DocText(#"""
        Every bullet payload node also carries machine-readable `audit-list-level` metadata. The value is the zero-based markdown nesting depth: `0` for a top-level audit entry, `1` for a first-level nested row and `2` for a second-level nested row. The visible bullet glyph and indentation remain the full-fidelity payload; the attribute is redundant structural evidence so list nesting survives downstream extraction or rendering passes that normalise leading whitespace. Continuation blocks that resume a parent bullet after nested rows have no list-level attribute because they are not new list items. The fidelity note carries `audit-source-sha256` metadata: SHA-256 over the UTF-8 text of the inclusive markdown source span, including the section heading and final nonblank ledger row, with every source row terminated by `\n`. The digest is provenance for the converted input, not a substitute for the line comparison; the checker recomputes it from the markdown source and requires an exact match in the page.
        """#)

        DocText(#"""
        Markdown strong-emphasis delimiters are removed. Plain single-asterisk emphasis is removed only when it is paired prose emphasis outside backtick code spans: a pair of asterisks wrapping prose letters, not adjacent to a word character or another asterisk. Asterisks inside backtick code spans and asterisks used in arithmetic, wildcard text or identifiers remain source text. Markdown links are flattened so `[label](target)` becomes the label alone when label and target are identical, and otherwise becomes the label, one space and the target in parentheses. No other citation, identifier, punctuation or line-break evidence is normalised; backtick code-span delimiters themselves are source text and are preserved.
        """#)

        DocText("Verification procedure").docHeading(1).tocID("verification-procedure")

        DocText(#"""
        The ledger check extracts the raw `DocText` payload blocks after each page's fidelity note, removes the eight-space result-builder indentation and concatenates their nonblank lines in order. It applies the transformations above to the markdown section body, drops blank markdown lines and compares the two line sequences as whole strings. A difference in even one space, citation, identifier or nested marker is a conversion failure. Node boundaries are then checked separately: every payload node must begin at a transformed source bullet or at a continuation block whose indentation returns it to an already open parent bullet, never in the middle of a bullet's uninterrupted continuation lines.
        """#)

        DocText(#"""
        The scan check then looks for conversion residue in the seventeen section pages: markdown strong-emphasis delimiters, markdown inline-link syntax, markdown dash bullet markers and paired prose emphasis delimiters. The scan is expected to find none. Arithmetic asterisks, wildcard asterisks and underscores inside identifiers are source content and are not residue. The same pass checks provenance: each source range starts at its markdown section heading and ends at the final nonblank line before the next section, whether or not a blank separator line follows that final line, and the page title, leading status node and documentation comment carry the section title and status exactly. The leading status node must carry a lower-case `audit-status` attribute and the fidelity note must carry `audit-source-path`, `audit-source-lines` and `audit-source-sha256` attributes matching the visible provenance and recomputed source digest. It also requires the shard index to name every section page exactly once with that same title, status and canonical path. The metadata census requires exactly 628 `audit-list-level` attributes at level `0`, 491 at level `1` and 32 at level `2`, with no list-level attribute on the 12 continuation blocks.
        """#)

        DocText(#"""
        The ledger check, node-boundary check, residue scan, provenance and source-digest scan, shard-index scan, list-level metadata census and verification-page census scan have a reference implementation in `spec-audit/systems/verify-systems-spec-audit.py`. The checker infers the repository root from its own location, accepts an overriding `--repo` argument and is run from the repository root as `python3 tessera-packages/tarwin/documentation/spec-audit/systems/verify-systems-spec-audit.py`. It exits nonzero and prints the first differing line or offending scan row when any of those scans fail, so a ledger fold is checked mechanically rather than by rereading prose. It also checks the documented strict-extraction page and flat-node census against the shard's source census; the extraction itself remains a compiler gate. The parse gate, typecheck gate and strict structural extraction remain separate compiler and `dockit` invocations because they need the Swift toolchain.
        """#)

        DocText(#"""
        The syntax check parses every Swift file in `tessera-packages/tarwin/documentation/spec-audit/systems` in the Swift compiler's parse mode. The typecheck gate copies those sources outside the repository, removes only the source-only `@DocPage` attribute line and typechecks the page bodies together against the built DocKit core module. Neither gate is a claim that the whole DocKit package or the central documentation index has been type-checked in the same operation.
        """#)

        DocText(#"""
        The structural check builds the `dockit` product and runs a strict documentation build over this directory. That exercises page metadata, raw-string extraction, flat result-builder recognition, heading modifiers, chained attributes and links, section derivation, search indexing and renderer-catalog construction. It must produce every shard page at its declared canonical path with zero warnings or other diagnostics.
        """#)

        DocText("Checkpoint census").docHeading(1).tocID("checkpoint-census")

        DocText(#"""
        The verified systems conversion carries 628 top-level audit ledger entries and 523 nested audit list rows: 491 first-level rows and 32 second-level rows. Those bullets start 1,151 payload nodes, each carrying the matching `audit-list-level` attribute; 12 parent continuation blocks that resume after nested lists are separate payload nodes without list-level attributes, giving 1,163 payload nodes and 12,942 nonblank transformed payload lines across the seventeen section pages. There are no unbulleted informative section bodies in this shard.
        """#)

        DocText(#"""
        §19 Device access and the kernel side of DeviceKit: 71 entries, 1,771 payload lines, 148 payload nodes.
        §20 Storage: 30 entries, 645 payload lines, 58 payload nodes.
        §21 Networking: 70 entries, 1,105 payload lines, 106 payload nodes.
        §22 GPU and accelerator support: 41 entries, 799 payload lines, 64 payload nodes.
        §23 The hypervisor: 22 entries, 530 payload lines, 47 payload nodes.
        §24 The reference virtual machine monitor: 45 entries, 938 payload lines, 95 payload nodes.
        """#)

        DocText(#"""
        §25 Security: 32 entries, 771 payload lines, 50 payload nodes.
        §26 Power and thermal management: 44 entries, 901 payload lines, 79 payload nodes.
        §27 Probes: 26 entries, 545 payload lines, 49 payload nodes.
        §28 Observability and debugging: 38 entries, 865 payload lines, 80 payload nodes.
        §29 Updates and soft reboot: 40 entries, 1,009 payload lines, 91 payload nodes.
        §30 Panics, watchdogs and recovery: 37 entries, 732 payload lines, 84 payload nodes.
        """#)

        DocText(#"""
        §31 LibTessera on Tarwin: 49 entries, 736 payload lines, 69 payload nodes.
        §32 Limits: 8 entries, 193 payload lines, 23 payload nodes.
        §33 Versioning: 9 entries, 246 payload lines, 24 payload nodes.
        §34 Conformance and performance: 58 entries, 1,109 payload lines, 88 payload nodes.
        §35 Diagnostics: 8 entries, 47 payload lines, 8 payload nodes.
        """#)

        DocText("Checkpoint result").docHeading(1).tocID("checkpoint-result")

        DocText(#"""
        At this conversion checkpoint all seventeen section pages compare exactly: zero missing lines, zero added payload lines, zero reordered lines and zero content differences. The residual-markdown, source-range, source-digest, status, provenance-metadata, shard-index and list-level metadata scans are clean, every Swift file in the systems shard passes the parse gate, the attribute-stripped page bodies typecheck against the DocKit core, and strict `dockit` extraction produces 19 pages and 1,264 flat nodes with zero warnings or other diagnostics.
        """#)

        DocText(#"""
        A later fold of the rolling audit invalidates this census when it changes the systems ledger. The correct response is not to drop the check or preserve a stale count: update the affected section pages, update this census and run `spec-audit/systems/verify-systems-spec-audit.py`, the parse gate, typecheck gate and strict structural extraction in the same request.
        """#)
    }
}
