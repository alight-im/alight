import DocKit

/// Conversion-integrity evidence for the DocKit conversion of the Tarwin and
/// Tessera implementation decision ledgers.
///
/// This page records what the conversion covers, the fidelity rules it follows,
/// the irregular source rows it preserves explicitly and the verification that
/// was run over the converted tree. It is additive evidence for the retirement
/// review of the markdown sources; it does not replace them while the DocKit
/// pipeline is still being brought up end-to-end.
@DocPage(title: "Decision ledger conversion integrity", path: "tarwin/decisions/conversion-integrity")
enum DecisionsConversionIntegrity {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Scope").docHeading(1).tocID("scope")

        DocText(#"""
        Two markdown decision sources are converted into DocKit pages beneath `tarwin/decisions`. The Tarwin implementation decision ledger `tessera-packages/tarwin/docs/decisions.md` carries 3,090 row-start lines in two sections: 2,138 rows in the main `Tarwin implementation decisions — 26.11.1` section and 952 rows in the `LibTessera on Tarwin (§31, libtessera/)` section. One LibTessera physical line also carries a second, embedded decision row, so the Tarwin ledger contains 3,091 logical decision rows. The cross-cutting Tessera implementation decision log `docs/decisions.md` carries 9 rows, TJ-001 through TJ-009.
        """#)

        DocText(#"""
        The converted tree therefore holds 3,100 decision pages: 2,138 pages for the main Tarwin section, 953 logical LibTessera pages and 9 Tessera log pages. It also holds the two context pages `TarwinImplementationDecisionLedger` and `TesseraImplementationDecisionLog`, this integrity page and 49 derived shard-navigation pages. Decision pages are sharded into 49 directories named by the lowercased decision-identifier prefix, one file per page, so a later ledger addition is a new file in an existing or new shard rather than an edit to a shared page.
        """#)

        DocText("Shard navigation").docHeading(1).tocID("shard-navigation")

        DocText(#"""
        The 49 navigation pages are root files named `DecisionShard<prefix>.swift` with page paths under `tarwin/decisions/shards`. Each links exactly the decision pages of its prefix shard in markdown-ledger source order. These pages are derived navigation only: their labels are ledger identifiers and they carry no compressed decision or rationale text, so the full-fidelity row pages remain the only converted ledger content. Navigation prose and both ledger context pages use stable shard names rather than volatile page counts or row links, so a later row in an existing shard does not edit either ledger context or rewrite shard prose merely to update derived metadata.
        """#)

        DocText("Additive maintenance contract").docHeading(1).tocID("additive-maintenance-contract")

        DocText(#"""
        A new ledger row converts to one new Swift page in the directory for its identifier prefix. The page filename carries the row digest, the page preserves its source cells verbatim, and the only navigation edit is the row link inserted in source order in that prefix's `DecisionShard` page. A new prefix likewise adds one new shard directory and one new shard-navigation page; only then does the owning ledger context gain one stable shard link.
        """#)

        DocText(#"""
        Neither ledger context enumerates row pages inside a shard, carries volatile row counts in its navigation prose or requires a rewrite when a row is appended to an existing shard. The central documentation index and the markdown sources are outside this conversion lane: the index lane integrates the rendered tree, and source retirement happens only after that integration is proven.
        """#)

        DocText("Fidelity rules").docHeading(1).tocID("fidelity-rules")

        DocText(#"""
        Decision and reason cells are preserved verbatim. No row is compressed into a summary, no missing text is invented and no corrupt text is repaired by guessing. Test references and evidence references embedded in reason cells remain verbatim inside those cells. References, ledger status and design rationale carried in additional unheaded markdown columns are preserved as separately headed content on the affected pages rather than being compressed away.
        """#)

        DocText(#"""
        Source-derived decision, reason and additional-cell sections use `DocMarkdown`, not `DocText`, because their source is markdown table-cell inline prose. `DocMarkdown` stores the same payload bytes while marking them as markdown for compilation and rendering, so inline code spans, emphasis and links keep the meaning they had in the source table without rewriting the preserved text. Conversion-authored provenance and explanatory prose remain `DocText` because they are not markdown source-cell content.
        """#)

        DocText(#"""
        Markdown table delimiters are not decision text. A pipe escaped for the markdown table with a preceding backslash is decoded to the literal vertical bar the table renderer would show, while bitwise-or and concatenation operators written with vertical bars remain inside the decision or reason cell that owns them. No converted page retains a backslash-escaped pipe.
        """#)

        DocText(#"""
        Rows whose markdown has only one populated cell after the identifier are converted with a single combined decision-and-rationale section: the conversion does not invent a boundary the source does not draw. 71 rows convert this way. Rows whose identifiers repeat in the markdown remain distinct pages in source order; the repeated identifiers are SY-001 (ledger lines 596 and 652), AR-045 (ledger lines 1732 and 1734) and RC-014 (ledger lines 2962 and 2986), and each affected page records its occurrence ordinal in its provenance.
        """#)

        DocText(#"""
        The headed Reason column is positional rather than inferred from its prose. Whenever a row carries populated text in that column its page labels the text Reason, even when the cell is itself a list of specification sections or also names rejected alternatives. Specification references, evidence references, rejected alternatives and ledger status are separate headings only for additional unheaded cells after the headed reason; they never replace the Reason section of a row that has one. Additional cells that are design rationale rather than references, status or rejected alternatives are labelled Additional implementation rationale, so no converted page uses a generic additional-column heading.
        """#)

        DocText("Irregular source rows").docHeading(1).tocID("irregular-source-rows")

        DocText(#"""
        The markdown ledger contains corruption the conversion preserves explicitly rather than silently repairing. Ledger line 2896 truncates the OB-091 reason cell mid-word at `zero initialization prevent` and then continues with an embedded PD-133 row whose row marker begins inside the same physical line. The conversion keeps both decisions as distinct pages: the OB-091 page records the mid-word ending and the absence of a closing table pipe, and the PD-133 page records that its row begins inside the preceding physical line. No missing text was invented for either row.
        """#)

        DocText(#"""
        Ledger line 2897 is an unheaded fragment beginning `t, because a hit's bound of 1,000,000 instructions` that exactly duplicates a suffix of the OB-093 row rather than forming a distinct decision. The fragment is retained verbatim on the OB-093 page under a stray-duplicate-suffix heading so the conversion drops no source text, with an explanation of what the fragment is.
        """#)

        DocText("Provenance and digests").docHeading(1).tocID("provenance-and-digests")

        DocText(#"""
        Every decision page records its markdown source path, physical line number and ledger section in a source-provenance section. Repeated identifiers also record their occurrence ordinal. Line numbers are conversion provenance for the markdown source as converted, not a stable external citation scheme: a future markdown edit can renumber later rows, while the page content and digest still identify the row that was converted.
        """#)

        DocText(#"""
        The eight hexadecimal digits immediately before `.swift` in each decision filename are the leading eight digits of the SHA-256 digest of the raw source row bytes used for that page, excluding the line terminator and before decoding markdown table escapes. For 3,098 decision pages those bytes are the whole physical markdown line. The two irregular line-2896 pages are the exceptions by necessity: the OB-091 digest covers the line prefix through its mid-word truncation, and the PD-133 digest covers the embedded row from its explicit `| PD-133` row marker through its closing pipe. This digest audit detects source drift independently of the prose comparison below.
        """#)

        DocText("Verification").docHeading(1).tocID("verification")

        DocText("Independent exact-cover audit").docHeading(2).tocID("independent-exact-cover-audit")

        DocText(#"""
        The exact-cover audit is independent of the conversion generator. For each decision page it reads the source path, physical line and ledger section from the page's provenance, extracts the content blocks under the source-derived headings Decision, Decision and rationale, Reason, Specification references, Evidence references, Rejected alternatives, Ledger status and Additional implementation rationale, and excludes the conversion-authored provenance block. Provenance is read from that block's explicit `Converted from` sentence, never by searching the whole page for a line number: decision prose can itself cite a line number. In the forward direction it decodes a markdown table escape `\|` in the named source row and requires every extracted block to occur exactly and in page order. In the reverse direction it removes the row marker and identifier, removes each extracted block once in that same order, and requires the residue to contain only table delimiters and separating whitespace. A dropped decision clause, evidence reference or test reference therefore cannot hide: it remains as non-table residue.
        """#)

        DocText(#"""
        This audit deliberately does not infer cells by naively splitting on every unescaped vertical bar. The markdown ledger uses vertical bars as operators as well as table delimiters: NET-039 writes a bitwise-or in `first offset << 32 | end offset`, EX-161 writes the output-stream rights `Read|Write`, AR-027 writes the feature pair `LPE|SSE`, MM-058 and MM-065 write `Write|Execute`, and LT-069 writes `W|X`. Those operators are decision or reason text, remain inside their owning sections and are removed with those sections during reverse coverage. Treating them as delimiters would manufacture empty or fragmentary cells that the headed markdown columns do not contain.
        """#)

        DocText(#"""
        The irregular rows receive separate exact checks rather than being forced through the regular whole-line digest rule. The OB-091 filename digest covers the line-2896 prefix through its documented mid-word ending; the PD-133 filename digest covers the embedded row from its explicit row marker through its closing pipe. On the OB-093 page only the explanatory paragraph that introduces the stray duplicate suffix is conversion metadata; the quoted suffix after that paragraph must equal the whole of physical line 2897 exactly, excluding only the line terminator, in addition to being an exact suffix of the OB-093 row.
        """#)

        DocText("Repeatable render gate").docHeading(2).tocID("repeatable-render-gate")

        DocText(#"""
        The render gate for this tree is strict compilation of exactly the decisions input, with the output directory chosen by the operator outside the repository:
        """#)

        DocCode(#"""
        output_directory="$(mktemp -d)"
        swift build --package-path swift-packages/dokit --product dockit
        dockit_bin="$(swift build --package-path swift-packages/dokit --show-bin-path)/dockit"
        "$dockit_bin" build \
          --pages tessera-packages/tarwin/documentation/decisions \
          --output "$output_directory/decisions" \
          --base-url /docs \
          --strict \
          --verbose
        """#, language: "sh")

        DocText(#"""
        The compiler is rebuilt from the checkout in every gate invocation and the exact freshly built executable is invoked. Reusing a pre-existing `dockit` binary is not a valid gate: a stale binary can compile the same input while omitting renderer contract changes made after that binary was built. A passing gate means the extractor emitted no diagnostics, every `doc:` link in the row, shard-navigation and context pages resolved, catalog validation emitted no diagnostics and all four compiler artifacts were written. The gate is intentionally narrower than the whole Tarwin documentation tree: it proves this conversion renders without making decision-ledger validation depend on unrelated subsystem pages.
        """#)

        DocText(#"""
        The converted tree was verified against the markdown sources in both directions. In the forward direction, every source-derived content section of every one of the 3,100 decision pages appears verbatim in the markdown row its provenance names after normalising whitespace and decoding table escapes. The only conversion-authored prose inside a decision page is the explanation introducing the OB-093 stray suffix; the quoted suffix itself is exactly the whole of ledger line 2897 after whitespace normalisation and is also an exact suffix of the OB-093 decision row.
        """#)

        DocText(#"""
        In the reverse direction, the decision, combined decision-and-rationale, reason and additional headed sections of each page cover all non-table-delimiter text of their source row in source order. The section sequence was also checked against the row's cell boundaries: adjacent source-derived sections have exactly the table delimiter of their source cells between them, apart from the explicitly irregular line-2896 rows. Once conversion metadata is excluded, every row reduces to its row marker, identifier, table delimiters and separating whitespace; the unheaded line 2897 is covered separately and exactly by the quoted stray suffix on the OB-093 page. No decision, reason, evidence reference or test reference was dropped.
        """#)

        DocText(#"""
        Structural verification of the conversion found no duplicate Swift enum names, no duplicate `@DocPage` paths and no duplicate page titles across the 3,103 Swift files then in this decisions tree, and every decision page sits in the shard directory named by its decision-identifier prefix. The positional-heading audit found 3,029 decision pages with a separate Reason section exactly matching the rows with separate headed reason text and 71 pages with the combined decision-and-rationale section, with no page repeating a heading or table-of-contents identifier. A digest comparison at main sequence 20227 found all 3,091 Tarwin row digests and all 9 Tessera row digests unchanged byte-for-byte. All 3,103 files were parsed cleanly as Swift under `swiftc -parse` after those audits at main sequence 20227.
        """#)

        DocText(#"""
        After shard navigation was added, a repeat structural audit across all 3,152 Swift files in the tree found no duplicate Swift enum names, no duplicate `@DocPage` paths and no duplicate page titles. Every one of the 49 navigation pages linked exactly the decision pages of its shard exactly once and in markdown-ledger source order, every navigation destination named an existing page path, the Tarwin ledger context linked all 48 Tarwin shards exactly once, and the Tessera log context linked the TJ shard plus all nine TJ row pages. The 49 navigation files and the three root context/integrity files parsed cleanly as Swift under `swiftc -parse`; combined with the earlier parse of the 3,100 row pages, every file in the present tree has been parsed.
        """#)

        DocText(#"""
        The complete markdown sources verified here have SHA-256 digests `1f01de92b6724461bbbfa4e92cf7a6dea4fe53f519a547d31a4d3b035754fc1b` for `tessera-packages/tarwin/docs/decisions.md` and `4b69e28d5f8c509cfc48392154836cddab93f2b23ef7e482ec2478ee5f5b2cb1` for `docs/decisions.md`. A repeat reverse cell-coverage audit at those digests removed every source-derived decision, reason and additional-cell section from its named row in source order and found no uncovered non-table text in any of the 3,100 decision pages. The unheaded physical line 2897 was also found exactly in the quoted stray-suffix section of the OB-093 page after whitespace normalisation.
        """#)

        DocText(#"""
        An independent repeat audit whose markdown inputs were unchanged at main sequence 20548 checked the same digests in both directions without relying on the conversion generator. Every source-derived content section of all 3,100 row pages was found in its provenance-named markdown row after whitespace normalisation and table-escape decoding. Removing those sections in source order left only row markers, identifiers, table delimiters and whitespace in every row. The audit also compared all 49 shard-navigation link sequences with the provenance line order of their shard files and found no ordering, missing-link or extra-link mismatch. In this revision, after conversion-integrity navigation was added to both ledger context pages, all 3,160 explicit `doc:` links in the tree resolve to an existing `@DocPage` path. The OB-093 conversion-authored stray-suffix explanation was excluded as metadata, while the quoted line-2897 suffix itself was again found exactly.
        """#)

        DocText(#"""
        The repeatable strict render gate above was run in this revision on a workspace based on main sequence 20548, after shard navigation, conversion-integrity cross-links and count-free additive navigation were in place. The 3,152 Swift files in this tree produced 3,152 documentation units, 22,191 flat nodes and 9,506 projected sections. Every unit identifier and every unit title was unique; extraction, link resolution and catalog validation emitted zero diagnostics, strict mode completed with zero warnings and all four compiler artifacts were written. This whole-tree result supersedes the earlier pre-navigation extraction check of 3,103 files, while the source-parse and destination audits recorded above remain part of the conversion evidence.
        """#)

        DocText(#"""
        Freshness audit at main sequence 20748: both markdown source digests were unchanged from the values above, all 3,098 whole-line filename digests matched their source rows and the two irregular line-2896 digests remained the necessary split-row exceptions. The compiled catalog had 3,152 unique page identifiers, titles and paths, and all 3,160 explicit `doc:` links resolved. Re-running the strict gate on the final tree produced 3,152 documentation units, 22,192 flat nodes and 9,506 projected sections with zero diagnostics, zero warnings and all four compiler artifacts written.
        """#)

        DocText(#"""
        Exact-cover audit at main sequence 20779: both markdown source digests remained the values above, all 6,242 sections under the regular source-derived headings across the 3,100 decision pages occurred exactly and in page order in their provenance-named rows, and reverse coverage left no non-table residue in any whole-line row. All 3,098 whole-line filename digests matched, the OB-091 and PD-133 split-row digests matched their documented inputs, and the quoted stray suffix equalled physical line 2897 exactly. All 49 shard-navigation pages linked their row pages exactly once in markdown-ledger source order; the tree had 3,152 unique Swift enum names, page titles and page paths, and all 3,160 explicit `doc:` links resolved. Re-running the strict gate on the final tree produced 3,152 documentation units, 22,197 flat nodes and 9,507 projected sections with zero diagnostics, zero warnings and all four compiler artifacts written.
        """#)

        DocText(#"""
        Tessera log audit at workspace sequence 20908: the cross-cutting source `docs/decisions.md` still had the digest above, and an audit independent of the conversion generator found exactly the nine row-start lines TJ-001 through TJ-009 and exactly one Swift page for each in the `tj` shard. Every filename digest matched the first eight SHA-256 digits of its physical markdown row, every page named its correct source line, every Decision and Reason section occurred exactly as the corresponding headed markdown cell, and both the Tessera log context and TJ shard navigation linked the nine pages exactly once in source order. This checked the mission-specific cross-cutting log directly rather than inferring its fidelity only from the larger Tarwin ledger audit.
        """#)

        DocText(#"""
        The strict render gate was then re-run in this workspace. The final tree produced 3,152 documentation units with unique identifiers, titles and paths; all 3,160 explicit `doc:` links resolved; extraction, link resolution and catalog validation emitted zero diagnostics; strict mode completed with zero warnings; and all four compiler artifacts were written. The final catalog contained 22,199 flat nodes and 9,507 projected sections.
        """#)

        DocText(#"""
        Round-11 reverification at workspace sequence 22999 repeated the mission-specific Tessera-log audit without using the conversion generator. `docs/decisions.md` still had the digest above and exactly the nine row-start lines TJ-001 through TJ-009 on physical lines 8 through 16; each row had exactly one page in the `tj` shard, each filename digest matched the first eight SHA-256 digits of its physical row, each provenance line number matched its source row, and every Decision and Reason section equalled its corresponding headed markdown cell exactly. Both the Tessera log context and the TJ shard navigation linked the nine row pages exactly once in source order, and all 3,160 explicit `doc:` links in the 3,152-file tree resolved to existing page paths.
        """#)

        DocText(#"""
        The same round independently re-ran the exact-cover audit across all 3,100 decision pages without using the conversion generator. All 6,242 sections under the regular source-derived headings occurred exactly and in page order in their provenance-named rows after decoding markdown table escapes; removing those sections in source order left only row markers, identifiers, table delimiters and whitespace in every logical row. All 3,098 whole-line filename digests matched, the OB-091 and PD-133 split-row digests matched their documented inputs, the quoted stray suffix equalled physical line 2897 exactly, and the only repeated identifiers remained the three documented pairs AR-045, RC-014 and SY-001. All 49 shard-navigation pages linked their 3,100 row pages exactly once in markdown-ledger source order.
        """#)

        DocText(#"""
        The round-11 strict render gate also passed with the final tree: 3,152 documentation units, unique identifiers, titles and paths, 22,202 flat nodes, 9,507 projected sections, zero extraction, link-resolution and catalog-validation diagnostics, zero strict warnings and all four compiler artifacts written.
        """#)

        DocText("Round-12 additive-navigation verification").docHeading(2).tocID("round-12-additive-navigation-verification")

        DocText(#"""
        Round 12 tightened the additive navigation contract itself: the Tessera implementation decision log context now links only the stable TJ shard navigation rather than mirroring every TJ row link. A later TJ row therefore changes only its new row page and the small TJ shard navigation, matching the Tarwin ledger context's existing shard-only shape; no row text was removed or compressed by that navigation change.
        """#)

        DocText(#"""
        Independent audits after that change, again not using the conversion generator, found all 6,242 source-derived sections across the 3,100 row pages exactly and in order in their provenance-named rows, with reverse coverage leaving no non-table residue. All filename digests matched the raw source-row bytes before table-escape decoding, including the two documented split-row exceptions; the quoted stray suffix still equalled physical line 2897. The mission-specific portion again found the unchanged `docs/decisions.md` digest, exactly the nine row-start lines TJ-001 through TJ-009 on physical lines 8 through 16, exactly one page for each in the `tj` shard, correct raw-row filename digests and provenance lines, and exact Decision and Reason cells. Structural audit found 3,152 unique Swift enums, page titles and page paths, every shard's links exactly in markdown source order, all 3,151 explicit `doc:` links resolved, and zero remaining direct TJ row links in the Tessera log context.
        """#)

        DocText(#"""
        The round-12 strict render gate passed on this final tree: 3,152 documentation units with unique identifiers, titles and paths, 22,200 flat nodes, 9,509 projected sections, zero extraction, link-resolution and catalog-validation diagnostics, zero strict warnings and all four compiler artifacts written.
        """#)

        DocText("Round-13 markdown-semantics verification").docHeading(2).tocID("round-13-markdown-semantics-verification")

        DocText(#"""
        Round 13 corrected the representation of all 6,242 source-derived decision, reason and additional-cell sections across the 3,100 row pages from plain `DocText` to `DocMarkdown`. This was a representation correction, not a rewrite of ledger text: the preserved payloads still compare byte-for-byte with their source cells after the documented markdown table-escape decoding, while compiled nodes now carry the markdown format attribute needed for source-faithful inline rendering. Provenance, navigation and conversion-authored explanatory prose were not reclassified as source-cell markdown.
        """#)

        DocText(#"""
        The independent exact-cover audit was repeated after that correction at workspace sequence 23872 without using the conversion generator. Both markdown source digests remained the values recorded above. All 6,242 source-derived sections across all 3,100 row pages occurred exactly and in page order in their provenance-named rows, and reverse coverage left only row markers, identifiers, table delimiters and whitespace in every one of the 3,100 logical source rows. All filename digests matched their raw source-row bytes, including the documented OB-091 and PD-133 split-row exceptions, and the quoted stray suffix still equalled physical line 2897 exactly.
        """#)

        DocText(#"""
        The mission-specific Tessera-log audit again found exactly the nine row-start lines TJ-001 through TJ-009 on physical lines 8 through 16 of `docs/decisions.md`, exactly one digest-named page for each in the `tj` shard, correct source-line provenance, and exact Decision and Reason payloads. Structural audit found 3,152 unique Swift enums, page titles and page paths across the decisions tree, all 49 shard-navigation pages linking their row pages exactly once in markdown-ledger source order, the Tessera context linking only the stable TJ shard navigation, and all 3,151 typed `doc:` links resolving to existing page paths.
        """#)

        DocText(#"""
        The round-13 strict render gate passed on the final tree: 3,152 documentation units with unique identifiers, titles and paths, 22,206 flat nodes, 9,510 projected sections, exactly 6,242 compiled nodes carrying the markdown format attribute, exactly 3,151 compiled link nodes, zero extraction, link-resolution and catalog-validation diagnostics, zero strict warnings and all four compiler artifacts written.
        """#)

        DocText("Round-14 compiled-artifact verification").docHeading(2).tocID("round-14-compiled-artifact-verification")

        DocText(#"""
        Round 14 synced the workspace cleanly to main sequence 23979 and repeated the mission-specific audit against the unchanged `docs/decisions.md` digest recorded above. The independent source audit again found exactly the nine row-start lines TJ-001 through TJ-009 on physical lines 8 through 16, exactly one digest-named page for each in the `tj` shard, correct filename digests from the raw row bytes, correct source-line provenance, exact Decision and Reason payloads, the TJ shard's nine links exactly in source order and no volatile direct TJ row links in the stable Tessera context.
        """#)

        DocText(#"""
        The same round audited the compiled renderer catalog rather than only the Swift sources. Each of the nine compiled TJ row pages contained exactly its source Decision and Reason cell as a compiled markdown-format node in source order, with no extra source-cell markdown node and with the correct line provenance retained in the compiled page. The catalog's 3,152 page identifiers, titles and paths were unique, and the strict compiler reported zero diagnostics.
        """#)

        DocText(#"""
        The round-14 strict render gate passed on the final tree: 3,152 documentation units with unique identifiers, titles and paths, 22,210 flat nodes, 9,511 projected sections, exactly 6,242 compiled nodes carrying the markdown format attribute, exactly 3,151 compiled link nodes, zero extraction, link-resolution and catalog-validation diagnostics, zero strict warnings and all four compiler artifacts written.
        """#)

        DocText("Round-15 renderer-surface verification").docHeading(2).tocID("round-15-renderer-surface-verification")

        DocText(#"""
        Round 15 corrected the operational render gate itself. The pre-existing executable used for the first artifact experiment predated the current DocKit navigation-tree encoding: it still strict-compiled the input, but its catalog omitted `navigationTree`. Rebuilding `dockit` from the checkout and rerunning the same input produced the current catalog contract with the serialised navigation tree. The repeatable gate above now requires that rebuild so stale-tool evidence cannot be mistaken for a current render.
        """#)

        DocText(#"""
        The round-15 audit then repeated the mission-specific source checks without using the conversion generator: `docs/decisions.md` retained the digest recorded above, exactly the nine row-start lines TJ-001 through TJ-009 remained on physical lines 8 through 16, each row had exactly one digest-named page in the `tj` shard with correct provenance, every Decision and Reason payload equalled its markdown cell exactly, the TJ shard linked the nine pages exactly once in source order and the stable Tessera context had no volatile direct row links. In the freshly compiled renderer catalog, both page lookup indexes contained all 3,152 pages with exact inverse mappings; the serialised navigation tree exposed exactly those nine children beneath `tarwin/decisions/tj` in source order with correct page indexes; the TJ shard's nine compiled link nodes resolved in source order; and every compiled TJ row still contained exactly its two source-cell markdown nodes.
        """#)

        DocText(#"""
        The same artifact audit covered the search and agent-facing surfaces rather than stopping at catalog presence. The agent inventory carried exactly 3,152 page entries, including the nine TJ rows in source order with their plain-text decision projections. The nine row pages produced exactly 27 sectioned search documents. Decoding the compact BM25 posting streams found source-cell terms in the correct body sections: `uint64` in the TJ-002 decision, `swiftqd` in the TJ-005 and TJ-006 decisions, `tmp` in the TJ-007 reason and `begintransaction` in the TJ-009 decision. These checks prove that the conversion's inline-code-bearing terms survive into the searchable renderer surface rather than merely remaining in Swift source.
        """#)

        DocText(#"""
        The round-15 strict render gate, using the freshly rebuilt compiler, passed on the final tree: 3,152 documentation units with unique identifiers, titles and paths, 22,215 flat nodes, 9,512 projected sections, exactly 6,242 compiled nodes carrying the markdown format attribute, exactly 3,151 compiled link nodes, zero extraction, link-resolution and catalog-validation diagnostics, zero strict warnings and all four compiler artifacts written.
        """#)

        DocText("Round-16 full-catalog exact-cover verification").docHeading(2).tocID("round-16-full-catalog-exact-cover-verification")

        DocText(#"""
        Round 16 synced the workspace cleanly through main sequence 24094 with both markdown source digests unchanged, then repeated the independent exact-cover audit without using the conversion generator. All 6,242 source-derived sections across the 3,100 row pages occurred exactly and in page order in their provenance-named rows after the documented whitespace normalisation and table-escape decoding; reverse coverage left no non-table residue, and filename digests and provenance had zero errors. The preservation shape was counted rather than sampled: 3,029 separate Decision and Reason pairs, 71 combined decision-and-rationale rows, 35 specification-reference sections, 8 evidence-reference sections, 65 rejected-alternative sections, 3 ledger-status sections and 2 additional-implementation-rationale sections. Embedded test and benchmark references therefore remain byte-exact within whichever source-derived decision, reason or combined cell carries them, while references carried by additional columns remain under their own headings.
        """#)

        DocText(#"""
        The same round newly compared the complete compiled renderer catalog, rather than only the nine mission-critical TJ pages or the Swift sources. For every one of the 3,100 row pages, the sequence of compiled nodes carrying the markdown format attribute equalled that page's source-derived payloads byte-for-byte and in order: 6,242 sections compared, 6,242 equal, with no missing or extra source-cell node. Both catalogue lookup indexes contained all 3,152 pages with exact inverse mappings, and all identifiers, paths and titles remained unique. The normalized bundle and renderer catalog were also compared as coordinated artifacts: their 3,152 unit/page sequences were in the same order and every compiled flat-node array was identical, with zero bundle diagnostics.
        """#)

        DocText(#"""
        The full renderer surface audit also left sampling behind. Every one of the 6,242 source-derived sections had a sectioned search document at its stable page and anchor in the compiled search artifact; every row-page URL occurred exactly once in the agent-facing `llms.txt` inventory; and all 49 shard-navigation pages linked their 3,100 row pages exactly once in markdown-ledger source order. This covers every decision, reason, specification reference, evidence reference, rejected alternative, ledger-status note and additional rationale section across the whole conversion, including the test and benchmark references embedded in source cells.
        """#)

        DocText(#"""
        The round-16 strict render gate, using the freshly rebuilt compiler, passed on the final tree: 3,152 documentation units with unique identifiers, titles and paths, 22,220 flat nodes, 9,513 projected sections, exactly 6,242 compiled nodes carrying the markdown format attribute, exactly 3,151 compiled link nodes, zero extraction, link-resolution and catalog-validation diagnostics, zero strict warnings and all four compiler artifacts written.
        """#)
    }
}
