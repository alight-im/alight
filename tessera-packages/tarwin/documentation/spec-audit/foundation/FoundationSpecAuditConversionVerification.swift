import DocKit

/// Verification contract and checkpoint census for the foundation specification-audit conversion.
///
/// This page is shard-local conversion metadata. It does not alter the evidence ledger and does not replace the markdown source while that source remains canonical.
@DocPage(title: "Tarwin foundation specification audit verification", path: "tarwin/spec-audit/foundation/conversion-verification")
enum FoundationSpecAuditConversionVerification {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        This page records how the §1–§18 foundation audit conversion is checked and the exact checkpoint census for that conversion. It is living shard metadata: a change to the foundation markdown ledger or to any foundation audit page must refresh the census, source digests, metadata and checks in the same request.
        """#)

        DocText("Fidelity invariant").docHeading(1).tocID("fidelity-invariant")

        DocText(#"""
        The foundation shard is faithfully converted only when six independent checks pass for every section page. First, every nonblank transformed markdown ledger line must equal the corresponding nonblank DocKit payload line exactly and in order, where the only transformations are structural list-marker and parent-continuation indentation removal. Second, every payload node must carry the correct one-based `audit-node-index` and `audit-node-source-lines` bounding span, and every bullet payload node must be a `DocMarkdown` node whose typed DocKit list level is exactly one greater than its zero-based `audit-list-level`. Third, every Swift source in the shard must parse as Swift. Fourth, the page bodies must typecheck against the DocKit core once the source-only `@DocPage` extraction attribute is removed. Fifth, the strict DocKit compiler extraction must produce one page at each declared canonical path with zero diagnostics, its foundation page and flat-node census must agree with the structural source census, and the extracted compact wire payload must preserve the same text, provenance and list structure end to end. Sixth, the source-range, source-digest and status provenance must agree with the markdown heading and ledger body. Page scaffolding, the leading status node, section headings and blank layout lines are outside the payload comparison; no ledger content line is outside it.
        """#)

        DocText(#"""
        The payload comparison is deliberately mechanical. It does not judge whether an audit entry is current, whether evidence is strong or whether a gap has since been closed by implication. Those judgements belong to the rolling markdown ledger. The DocKit conversion must not summarise, reorder, repair or omit them.
        """#)

        DocText("Flat-document transformations").docHeading(1).tocID("flat-document-transformations")

        DocText(#"""
        The source section heading is represented by the page title and leading status node rather than repeated as ledger payload. Blank markdown lines become layout separation between DocKit nodes rather than content. Hard line wrapping and all remaining indentation are preserved inside the payload lines.
        """#)

        DocText(#"""
        Top-level markdown dash bullets become typed DocKit list items at level `1`, first-level nested dash bullets become level `2` and second-level nested dash bullets become level `3`. List nesting in the ledger increments by exactly two spaces of indentation per level. That indentation and the dash marker are structural data rather than payload text, so the first payload line is the source text after the marker. Continuation lines of an uninterrupted bullet are not transformed at all: they carry their source indentation into the payload unchanged. Each source bullet starts a payload node in source scan order. When a parent bullet resumes after nested rows, that resumed continuation block is a separate unlisted markdown node. Its minimum continuation indentation (two spaces for a level-0 parent, plus two spaces for each additional level) is structural data represented by `audit-continuation-level` metadata and removed from the payload, while any deeper indentation remains exact.
        """#)

        DocText(#"""
        Every bullet payload node also carries machine-readable `audit-list-level` metadata. The value is the zero-based markdown nesting depth: `0` for a top-level audit entry, `1` for a first-level nested row and `2` for a second-level nested row. The typed DocKit list level is one greater because DocKit's public list-level API is one-based. The metadata is redundant structural evidence so list nesting survives downstream extraction or rendering passes that normalise typed nodes or leading whitespace. Parent continuation blocks have neither a typed list level nor list-level metadata because they are not new list items; they instead carry `audit-continuation-level` metadata recording the zero-based level of the parent bullet they resume. Every payload node, including parent continuation blocks and the two unbulleted informative bodies, carries one-based `audit-node-index` metadata in page source scan order and `audit-node-source-lines` metadata naming the one-based inclusive markdown line span bounding that node. The bounding span can cross blank layout lines that are not payload; it never widens or rewrites the ledger text. This node-level provenance lets an auditor jump from a rendered requirement, mechanism, partial mechanism or unresolved gap back to its exact rolling-ledger evidence without reparsing the whole section. The fidelity note carries `audit-source-sha256` metadata: SHA-256 over the UTF-8 text of the inclusive markdown source span, including the section heading and final nonblank ledger row, with every source row terminated by `\n`. The digest is provenance for the converted input, not a substitute for the line comparison; the checker recomputes it from the markdown source and requires an exact match in the page.
        """#)

        DocText(#"""
        Inline markdown is not transformed at all. Strong and plain emphasis delimiters, backtick code-span delimiters, link labels and link targets remain exact source text inside `DocMarkdown` payload nodes. DocKit already treats text as markdown source where marked, extracts inline links in compiler passes and renders inline emphasis without turning block punctuation into document structure, so stripping or flattening those constructs would lose evidence rather than convert it. Arithmetic asterisks, wildcard asterisks and underscores inside identifiers remain source text by the same rule. No citation, identifier, punctuation or line-break evidence is normalised.
        """#)

        DocText("Verification procedure").docHeading(1).tocID("verification-procedure")

        DocText(#"""
        The ledger check extracts every raw `DocMarkdown` payload block, including a block whose raw-string delimiter is widened beyond terminator-shaped or escape-shaped evidence, removes the eight-space result-builder indentation and concatenates its nonblank lines in order. The delimiter width is Swift transport rather than payload. It applies only the structural list-marker and continuation-indentation transformations above to the markdown section body, drops blank markdown lines and compares the two line sequences as whole strings. The same node scan compares `audit-node-index` with the node's one-based scan position and `audit-node-source-lines` with the bounding one-based inclusive markdown span. A difference in even one space, citation, identifier, emphasis delimiter, link target, continuation indent, continuation level, node ordinal or source-line endpoint is a conversion failure. Node boundaries are checked separately: every payload node must begin at a source bullet, at a parent continuation block or at the start of an unbulleted informative body, never in the middle of a bullet's uninterrupted continuation lines.
        """#)

        DocText(#"""
        The list-structure scan then requires every bullet payload node to be a `DocMarkdown` node with a typed DocKit list level exactly one greater than its `audit-list-level`, rejects visible substitute bullet glyphs and allows no list structure on a parent continuation block or unbulleted informative body. The same pass checks provenance: each source range starts at its markdown section heading and ends at the final nonblank line before the next section, whether or not a blank separator line follows that final line, and the page title, leading status node and documentation comment carry the section title and status exactly. The leading status node must carry a lower-case `audit-status` attribute and the fidelity note must carry exactly one `audit-source-path` attribute for the rolling ledger plus `audit-source-lines` and `audit-source-sha256` attributes matching the visible provenance and recomputed source digest. The scan also derives each canonical lowercase DocKit path from its markdown section title, with the explicit machine-checked exception that §1 retains the already published concise route `01-status-scope-and-rules`, and requires the `@DocPage` route to match it. It requires the shard index to name every section page exactly once with that same title, status and canonical path, and requires the index's machine-readable `audit-informative-sections`, `audit-mechanism-sections` and `audit-partial-sections` metadata to equal the status census extracted from the section pages exactly, with the visible status-summary sentence regenerated mechanically from that same census. The metadata census requires exactly 460 `audit-list-level` attributes at level `0`, 391 at level `1` and 22 at level `2`, exactly 879 `audit-node-index`/`audit-node-source-lines` pairs and exactly 4 `audit-continuation-level` attributes on the 4 unlisted parent continuation blocks. Typed DocKit list-item censuses at levels `1`, `2` and `3` match the audit-list census.
        """#)

        DocText(#"""
        The ledger check, node-boundary check, list-structure scan, node-provenance scan, provenance and source-digest scan, shard-index scan, list-level metadata census, node-provenance census, typed-list census, flat-node census and extracted-wire fidelity scan have a reference implementation in the Swift package `spec-audit/foundation/verification`, whose executables are `verify-foundation-spec-audit` and `generate-foundation-spec-audit`. The package keeps the checker and generator in the `FoundationSpecAuditVerificationCore` target so its XCTest target exercises the markdown transformation, unbulleted-body handling, payload extraction, section-span and digest behavior, canonical paths, status censuses, corruption detection, widened raw-string evidence transport, flat-node counting, compact-wire extraction fidelity, foundation-scale extraction-scan and regeneration benchmarks and exact regeneration of the current shard; the executable targets are only command-line adaptation. The generator uses the same markdown transformation and rewrites only the eighteen mechanical section pages: `--check` proves they exactly match the ledger without writing and `--write` regenerates them when a fold lands. The shard index, verification census and central catalogue remain deliberate human-reviewed documentation updates rather than blind rewrites. The targeted verifier tests are run as `swift test -Xswiftc -disable-batch-mode --jobs 2 --package-path tessera-packages/tarwin/documentation/spec-audit/foundation/verification --filter FoundationSpecAuditVerifierTests`. The checker infers the repository root from the current directory or its executable location, accepts an overriding `--repo` argument and is run from the repository root as `swift run -Xswiftc -disable-batch-mode --jobs 2 --package-path tessera-packages/tarwin/documentation/spec-audit/foundation/verification verify-foundation-spec-audit`. After a strict `dockit` build, adding `--extracted-bundle <output>/documentation-bundle.json` to that invocation makes the same checker require an empty extraction-diagnostic array, compare the extracted foundation page and flat-node census with the structural source census and compare every extracted payload node's text, provenance metadata, typed list level, continuation level and markdown format with the rolling-ledger transformation end to end while rejecting malformed compact-wire node shapes. The generator uses the same invocation shape with `generate-foundation-spec-audit --check` as the read-only reproducibility gate or `generate-foundation-spec-audit --write` after a ledger fold. The compiler option precedes the executable name so the invocation remains correct with plain SwiftPM and with the shared-machine Swift queue. The checker exits nonzero and prints every offending scan row when any of its scans fail; the generator's check mode likewise exits nonzero and names every stale page, so a ledger fold is checked mechanically rather than by rereading prose. The flat-node census counts the top-level expressions of each page's flat `[DocNode]` builder structurally, skipping string contents, comments and nested brackets so payload punctuation never affects the count. Because every page in this shard uses the flat builder with no conditionals or loops, each top-level builder expression is exactly one flat node in strict `dockit` extraction, so the structural census is the extraction census. The parse gate, typecheck gate and strict structural extraction remain separate compiler and `dockit` invocations because they need the Swift toolchain.
        """#)

        DocText(#"""
        The syntax check parses every Swift page file directly in `tessera-packages/tarwin/documentation/spec-audit/foundation` in the Swift compiler's parse mode. The typecheck gate copies those page sources outside the repository, removes only the source-only `@DocPage` attribute line and typechecks the page bodies together against the built DocKit core module. Neither gate is a claim that the whole DocKit package, the verification package or the central documentation index has been type-checked in the same operation.
        """#)

        DocText(#"""
        The structural check runs a strict documentation build with every root documentation page file in this directory as an explicit page input. Use `swift run -Xswiftc -disable-batch-mode --jobs 2 --package-path swift-packages/dokit dockit build` from the repository root, repeat `--pages` once for each root `*.swift` page file in this directory rather than passing the directory itself, and finish the invocation with `--output <output> --strict`. The verifier package is host tooling rather than documentation input and is deliberately not part of that page set. The structural check exercises page metadata, raw-string extraction, flat result-builder recognition, heading modifiers, explicit DocKit link construction and resolution, section derivation, search indexing and renderer-catalog construction. It must produce every shard page at its declared canonical path with zero warnings or other diagnostics. The resulting documentation bundle is then passed back to `verify-foundation-spec-audit --extracted-bundle`; a count-only extraction pass is insufficient because compact-wire corruption could otherwise reorder or alter evidence after the source scans have passed.
        """#)

        DocText("Checkpoint census").docHeading(1).tocID("checkpoint-census")

        DocText(#"""
        The verified foundation conversion carries 460 top-level audit ledger entries and 413 nested audit list rows: 391 first-level rows and 22 second-level rows. Those bullets start 873 payload nodes, each carrying the matching typed list level and `audit-list-level` attribute; 4 parent continuation blocks that resume after nested rows and two unbulleted informative section bodies are separate unlisted payload nodes, giving 879 payload nodes and 10,265 nonblank transformed payload lines across the eighteen section pages.
        """#)

        DocText(#"""
        §1 Status, scope and rules for implementers: 6 entries, 44 payload lines, 10 payload nodes.
        §2 Terminology: one unbulleted body, 4 payload lines, 1 payload node.
        §3 Goals, non-goals and related work: one unbulleted body, 5 payload lines, 1 payload node.
        §4 Architecture: 12 entries, 211 payload lines, 24 payload nodes.
        §5 Hardware requirements: 32 entries, 623 payload lines, 55 payload nodes.
        §6 Boot: 41 entries, 1,009 payload lines, 90 payload nodes.
        """#)

        DocText(#"""
        §7 Images and the loader: 29 entries, 632 payload lines, 43 payload nodes.
        §8 The Swift kernel profile: 40 entries, 1,011 payload lines, 78 payload nodes.
        §9 Objects, handles and rights: 15 entries, 477 payload lines, 35 payload nodes.
        §10 System calls: 46 entries, 764 payload lines, 70 payload nodes.
        §11 Processes, jobs and threads: 28 entries, 641 payload lines, 54 payload nodes.
        §12 Scheduling: 38 entries, 895 payload lines, 76 payload nodes.
        """#)

        DocText(#"""
        §13 Virtual memory: 41 entries, 839 payload lines, 59 payload nodes.
        §14 Kernel memory allocation: 21 entries, 472 payload lines, 40 payload nodes.
        §15 Synchronization: 18 entries, 392 payload lines, 38 payload nodes.
        §16 Inter-process communication: 43 entries, 931 payload lines, 86 payload nodes.
        §17 Time and timers: 27 entries, 638 payload lines, 72 payload nodes.
        §18 Interrupts, exceptions and traps: 23 entries, 677 payload lines, 47 payload nodes.
        """#)

        DocText("Checkpoint result").docHeading(1).tocID("checkpoint-result")

        DocText(#"""
        At this conversion checkpoint all eighteen section pages compare exactly: zero missing lines, zero added payload lines, zero reordered lines and zero content differences. The list-structure, node-provenance, source-range, source-digest, canonical-path, status, provenance-metadata, shard-index, list-level metadata and typed-list scans are clean, every Swift file in the foundation shard passes the parse gate, the attribute-stripped page bodies typecheck against the DocKit core, the verifier package's targeted behavioral test suite passes, and strict `dockit` extraction produces 20 pages and 989 flat nodes with zero warnings or other diagnostics for this shard when that compiler gate runs successfully. The original conversion checkpoint reached that extraction result. All eighteen section catalogue links and the conversion-verification link on the shard index resolve to their pages. The extracted compact-wire comparison is implemented for the resulting bundle and covered by behavioral fixtures; it is run with `--extracted-bundle` whenever strict extraction is repeated. Strict extraction remains a required end-to-end gate after every refresh: until a rerun completes, extraction validation is outstanding and the historical extraction result must not be represented as a fresh pass.
        """#)

        DocText(#"""
        A later fold of the rolling audit invalidates this census when it changes the foundation ledger. The correct response is not to drop the check or preserve a stale count: regenerate the affected section pages and their node provenance and source digests with `generate-foundation-spec-audit --write`, update this census and the shard-index census deliberately, then run the Swift `verify-foundation-spec-audit` checker with `--extracted-bundle`, its targeted tests, the parse gate, typecheck gate and strict structural extraction in the same request.
        """#)
    }
}
