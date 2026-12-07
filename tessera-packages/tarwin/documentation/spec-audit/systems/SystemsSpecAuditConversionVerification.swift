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
        The systems shard is faithfully converted only when six independent checks pass for every section page. First, every nonblank transformed markdown ledger line must equal the corresponding nonblank DocKit payload line exactly and in order, where the only transformations are structural list-marker and parent-continuation indentation removal. Second, every payload node must carry the correct one-based `audit-node-index` and `audit-node-source-lines` bounding span, and every bullet payload node must be a `DocMarkdown` node whose typed DocKit list level is exactly one greater than its zero-based `audit-list-level`. Third, every Swift source in the shard must parse as Swift. Fourth, the page bodies must typecheck against the DocKit core once the source-only `@DocPage` extraction attribute is removed. Fifth, the strict DocKit compiler extraction must produce one page at each declared canonical path with zero diagnostics. Sixth, the source-range, source-digest and status provenance must agree with the markdown heading and ledger body. Page scaffolding, the leading status node, section headings and blank layout lines are outside the payload comparison; no ledger content line is outside it.
        """#)

        DocText(#"""
        The payload comparison is deliberately mechanical. It does not judge whether an audit entry is current, whether evidence is strong or whether a gap has since been closed by implication. Those judgements belong to the rolling markdown ledger. The DocKit conversion must not summarise, reorder, repair or omit them.
        """#)

        DocText("Flat-document transformations").docHeading(1).tocID("flat-document-transformations")

        DocText(#"""
        The source section heading is represented by the page title and leading status node rather than repeated as ledger payload. Blank markdown lines become layout separation between DocKit nodes rather than content. Hard line wrapping and all remaining indentation are preserved inside the payload lines.
        """#)

        DocText(#"""
        Top-level markdown dash bullets become typed DocKit list items at level `1`, first-level nested dash bullets become level `2` and second-level nested dash bullets become level `3`. List nesting in the ledger increments by exactly two spaces of indentation per level. That indentation and the dash marker are structural data rather than payload text, so the first payload line is the source text after the marker. Continuation lines of an uninterrupted bullet are not transformed at all: they carry their source indentation into the payload unchanged. Each source bullet starts a payload node in source scan order. When a parent bullet resumes after nested rows, that resumed continuation block is a separate unlisted markdown node. Its minimum continuation indentation (two spaces for a level-0 parent, plus two spaces for each additional level) is structural data represented by `audit-continuation-level` metadata and removed from the payload, while any deeper indentation remains exact. Numbered rows inside a bullet remain numbered rows verbatim: their numbers carry the source ordering and are not rewritten as bullets.
        """#)

        DocText(#"""
        Every bullet payload node also carries machine-readable `audit-list-level` metadata. The value is the zero-based markdown nesting depth: `0` for a top-level audit entry, `1` for a first-level nested row and `2` for a second-level nested row. The typed DocKit list level is one greater because DocKit's public list-level API is one-based. The metadata is redundant structural evidence so list nesting survives downstream extraction or rendering passes that normalise typed nodes or leading whitespace. Parent continuation blocks have neither a typed list level nor list-level metadata because they are not new list items; they instead carry `audit-continuation-level` metadata recording the zero-based level of the parent bullet they resume. Every payload node, including those parent continuation blocks, carries one-based `audit-node-index` metadata in page source scan order and `audit-node-source-lines` metadata naming the one-based inclusive markdown line span bounding that node. The bounding span can cross blank layout lines that are not payload; it never widens or rewrites the ledger text. This node-level provenance lets an auditor jump from a rendered requirement, mechanism, partial mechanism or unresolved gap back to its exact rolling-ledger evidence without reparsing the whole section. The fidelity note carries `audit-source-sha256` metadata: SHA-256 over the UTF-8 text of the inclusive markdown source span, including the section heading and final nonblank ledger row, with every source row terminated by `\n`. The digest is provenance for the converted input, not a substitute for the line comparison; the checker recomputes it from the markdown source and requires an exact match in the page.
        """#)

        DocText(#"""
        Inline markdown is not transformed at all. Strong and plain emphasis delimiters, backtick code-span delimiters, link labels and link targets remain exact source text inside `DocMarkdown` payload nodes. DocKit already treats text as markdown source where marked, extracts inline links in compiler passes and renders inline emphasis without turning block punctuation into document structure, so stripping or flattening those constructs would lose evidence rather than convert it. Arithmetic asterisks, wildcard asterisks and underscores inside identifiers remain source text by the same rule. No citation, identifier, punctuation or line-break evidence is normalised.
        """#)

        DocText("Verification procedure").docHeading(1).tocID("verification-procedure")

        DocText(#"""
        The ledger check extracts every raw `DocMarkdown` payload block, removes the eight-space result-builder indentation and concatenates its nonblank lines in order. It applies only the structural list-marker and continuation-indentation transformations above to the markdown section body, drops blank markdown lines and compares the two line sequences as whole strings. The same node scan compares `audit-node-index` with the node's one-based scan position and `audit-node-source-lines` with the bounding one-based inclusive markdown span. A difference in even one space, citation, identifier, emphasis delimiter, link target, continuation indent, continuation level, node ordinal or source-line endpoint is a conversion failure. Node boundaries are checked separately: every payload node must begin at a source bullet or at a parent continuation block, never in the middle of a bullet's uninterrupted continuation lines.
        """#)

        DocText(#"""
        The list-structure scan then requires every bullet payload node to be a `DocMarkdown` node with a typed DocKit list level exactly one greater than its `audit-list-level`, rejects visible substitute bullet glyphs and allows no list structure on a parent continuation block. It also requires exactly one typed list item and exactly one `audit-list-level` attribute on every bullet, neither form of list metadata on a parent continuation block, exactly one `audit-continuation-level` attribute on every continuation block and exactly one `audit-node-index` and `audit-node-source-lines` attribute on every payload node; duplicate or malformed extra occurrences fail even when shard-wide census totals would otherwise balance. The same pass checks provenance: each source range starts at its markdown section heading and ends at the final nonblank line before the next section, whether or not a blank separator line follows that final line, and the page title, leading status node and documentation comment carry the section title and status exactly. The leading status node must carry a lower-case `audit-status` attribute and the fidelity note must carry exactly one `audit-source-path` attribute for the rolling ledger plus `audit-source-lines` and `audit-source-sha256` attributes matching the visible provenance and recomputed source digest. The scan also derives each canonical lowercase DocKit path from its markdown section title and requires the `@DocPage` route to match it. It requires the shard index to name every section page exactly once with that same title, status and canonical path, and requires the index's machine-readable `audit-mechanism-sections`, `audit-partial-sections` and `audit-gap-sections` metadata to equal the status census extracted from the section pages exactly, with the visible status-summary sentence regenerated mechanically from that same census. Every status attribute remains present even when its bucket is empty; an empty bucket is an empty comma-separated value in the metadata and has no parenthetical section list in the visible summary. The metadata census requires exactly 628 `audit-list-level` attributes at level `0`, 491 at level `1` and 32 at level `2`, exactly 1,163 `audit-node-index`/`audit-node-source-lines` pairs and exactly 12 `audit-continuation-level` attributes on the 12 unlisted parent continuation blocks. Typed DocKit list-item censuses at levels `1`, `2` and `3` match the audit-list census.
        """#)

        DocText(#"""
        The ledger check, node-boundary check, list-structure scan, node-provenance scan, provenance and source-digest scan, shard-index scan, list-level metadata census, node-provenance census, typed-list census, flat-node census and extracted-wire fidelity scan have a reference implementation in the Swift package `spec-audit/systems/verification`, whose executable is `verify-systems-spec-audit`. The package keeps the checker in the `SystemsSpecAuditVerificationCore` target so its XCTest target exercises the markdown transformation, payload extraction, section-span and digest behavior, canonical paths, status censuses, corruption detection, conversion writing, difference detection, flat-node counting, compact-wire extraction fidelity and documentation-scale transformation, section-span-extraction, payload-extraction, flat-builder-counting, source-digest, end-to-end section-check, deterministic section and shard-index rendering, raw-string-delimiter widening and whole-conversion benchmarks whose assertions check exact node and line behavior rather than wall-clock constants; the executable targets are only command-line adaptation. The companion executable `convert-systems-spec-audit` uses the same core transformation to regenerate the canonical section pages and shard index after a rolling-ledger fold. Its default `--check` mode compares every generated page byte-for-byte without writing, while `--write` rewrites only differing generated pages; it refuses structurally invalid ledger rows, derives section catalogue links and the machine-readable status census from the same markdown headings as the section pages, records that mechanical provenance in the shard-index documentation comment, and widens each payload raw-string delimiter one pound beyond the longest embedded closing-delimiter run so every finite ledger row remains representable exactly. The byte comparison reads file data directly so canonically equivalent but byte-different UTF-8 is still drift, and ordinary Swift string metadata escapes quotes and backslashes without changing payload text. Run the check from the repository root as `swift run -Xswiftc -disable-batch-mode --jobs 2 --package-path tessera-packages/tarwin/documentation/spec-audit/systems/verification convert-systems-spec-audit --check`. The targeted verifier tests are run as `swift test -Xswiftc -disable-batch-mode --jobs 2 --package-path tessera-packages/tarwin/documentation/spec-audit/systems/verification --filter SystemsSpecAuditVerifierTests`. The checker infers the repository root from the current directory or its executable location, accepts an overriding `--repo` argument and is run from the repository root as `swift run -Xswiftc -disable-batch-mode --jobs 2 --package-path tessera-packages/tarwin/documentation/spec-audit/systems/verification verify-systems-spec-audit`. After a strict `dockit` build, adding `--extracted-bundle <output>/documentation-bundle.json` to that invocation makes the same checker require an empty extraction-diagnostic array, compare the extracted systems page and flat-node census with the structural source census and compare every extracted payload node's text, provenance metadata, typed list level, continuation level and markdown format with the rolling-ledger transformation end to end while rejecting malformed compact-wire node shapes. The compiler option precedes the executable name so the invocation remains correct with plain SwiftPM and with the shared-machine Swift queue. It exits nonzero and prints the first differing line or offending scan row when any of those scans fail, so a ledger fold is checked mechanically rather than by rereading prose. The flat-node census counts the top-level expressions of each page's flat `[DocNode]` builder structurally, skipping string contents, comments and nested brackets so payload punctuation never affects the count. Because every page in this shard uses the flat builder with no conditionals or loops, each top-level builder expression is exactly one flat node in strict `dockit` extraction, so the structural census is the extraction census. The payload extractor scans each page's UTF-8 bytes with linear-time delimiter recognition, recognises only line-anchored payload openers in the canonical eight-space flat-builder shape, matches each opener's raw-string pound width with the corresponding closing delimiter, parses modifier metadata as it consumes it and reuses those counts for the list-level, typed-list and node-provenance censuses rather than rereading or reparsing section sources for them; both that scan and the flat-builder counter avoid per-position slice allocation, while source-digest compression reads each padded block in place and reuses one message schedule rather than copying every 64-byte block, keeping verification proportional to source size at documentation scale. The parse gate, typecheck gate and strict structural extraction remain separate compiler and `dockit` invocations because they need the Swift toolchain.
        """#)

        DocText(#"""
        The syntax check parses every Swift page file directly in `tessera-packages/tarwin/documentation/spec-audit/systems` in the Swift compiler's parse mode. The typecheck gate copies those page sources outside the repository, removes only the source-only `@DocPage` attribute line and typechecks the page bodies together against the built DocKit core module. Neither gate is a claim that the whole DocKit package, the verification package or the central documentation index has been type-checked in the same operation.
        """#)

        DocText(#"""
        The structural check runs a strict documentation build with every root documentation page file in this directory as an explicit page input. Use `swift run -Xswiftc -disable-batch-mode --jobs 2 --package-path swift-packages/dokit dockit build` from the repository root, repeat `--pages` once for each root `*.swift` page file in this directory rather than passing the directory itself, and finish the invocation with `--output <output> --strict`. The verifier package is host tooling rather than documentation input and is deliberately not part of that page set. The structural check exercises page metadata, raw-string extraction, flat result-builder recognition, heading modifiers, explicit DocKit link construction and resolution, section derivation, search indexing and renderer-catalog construction. It must produce every shard page at its declared canonical path with zero warnings or other diagnostics. The resulting documentation bundle is then passed back to `verify-systems-spec-audit --extracted-bundle`; a count-only extraction pass is insufficient because compact-wire corruption could otherwise reorder or alter evidence after the source scans have passed.
        """#)

        DocText("Checkpoint census").docHeading(1).tocID("checkpoint-census")

        DocText(#"""
        The verified systems conversion carries 628 top-level audit ledger entries and 523 nested audit list rows: 491 first-level rows and 32 second-level rows. Those bullets start 1,151 payload nodes, each carrying the matching typed list level and `audit-list-level` attribute; 12 parent continuation blocks that resume after nested lists are separate unlisted payload nodes carrying `audit-continuation-level` metadata, giving 1,163 payload nodes and 12,942 nonblank transformed payload lines across the seventeen section pages. There are no unbulleted informative section bodies in this shard.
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
        At this conversion checkpoint all seventeen section pages compare exactly: zero missing lines, zero added payload lines, zero reordered lines and zero content differences. The list-structure, node-provenance, source-range, source-digest, canonical-path, status, provenance-metadata, shard-index, list-level metadata and typed-list scans are clean, every Swift file in the systems shard passes the parse gate, the attribute-stripped page bodies typecheck against the DocKit core, the verifier package's targeted behavioral test suite passes, `convert-systems-spec-audit --check` reproduces all seventeen section pages and the shard index byte-for-byte, strict `dockit` extraction produces 19 pages and 1,265 flat nodes with zero warnings or other diagnostics, and the extracted compact wire preserves all 1,163 payload nodes exactly. All seventeen section catalogue links on the shard index resolve to their section pages.
        """#)

        DocText(#"""
        A later fold of the rolling audit invalidates this census when it changes the systems ledger. The correct response is not to drop the check or preserve a stale count: regenerate the affected section pages and shard index with `convert-systems-spec-audit --write`, review that generated diff rather than hand-editing payload provenance or status links, update this census and run the Swift `verify-systems-spec-audit` checker, `convert-systems-spec-audit --check`, the targeted tests, the parse gate, typecheck gate and strict structural extraction in the same request.
        """#)
    }
}
