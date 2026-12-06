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
        The 49 navigation pages are root files named `DecisionShard<prefix>.swift` with page paths under `tarwin/decisions/shards`. Each links exactly the decision pages of its prefix shard in markdown-ledger source order. These pages are derived navigation only: their labels are ledger identifiers and they carry no compressed decision or rationale text, so the full-fidelity row pages remain the only converted ledger content. Navigation prose and the Tarwin ledger context use stable shard names rather than volatile page counts, so a later row in an existing shard does not edit the ledger context or rewrite shard prose merely to update derived metadata; the Tessera log context links the TJ shard as well as its nine row pages directly.
        """#)

        DocText("Fidelity rules").docHeading(1).tocID("fidelity-rules")

        DocText(#"""
        Decision and reason cells are preserved verbatim. No row is compressed into a summary, no missing text is invented and no corrupt text is repaired by guessing. Test references and evidence references embedded in reason cells remain verbatim inside those cells. References, ledger status and design rationale carried in additional unheaded markdown columns are preserved as separately headed content on the affected pages rather than being compressed away.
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
        The eight hexadecimal digits immediately before `.swift` in each decision filename are the leading eight digits of the SHA-256 digest of the source row text used for that page, excluding the line terminator. For 3,098 decision pages that text is the whole physical markdown line. The two irregular line-2896 pages are the exceptions by necessity: the OB-091 digest covers the line prefix through its mid-word truncation, and the PD-133 digest covers the embedded row from its explicit `| PD-133` row marker through its closing pipe. This digest audit detects source drift independently of the prose comparison below.
        """#)

        DocText("Verification").docHeading(1).tocID("verification")

        DocText("Repeatable render gate").docHeading(2).tocID("repeatable-render-gate")

        DocText(#"""
        The render gate for this tree is strict compilation of exactly the decisions input, with the output directory chosen by the operator outside the repository:
        """#)

        DocCode(#"""
        output_directory="$(mktemp -d)"
        dockit build \
          --pages tessera-packages/tarwin/documentation/decisions \
          --output "$output_directory/decisions" \
          --base-url /docs \
          --strict \
          --verbose
        """#, language: "sh")

        DocText(#"""
        A passing gate means the extractor emitted no diagnostics, every `doc:` link in the row, shard-navigation and context pages resolved, catalog validation emitted no diagnostics and all four compiler artifacts were written. The gate is intentionally narrower than the whole Tarwin documentation tree: it proves this conversion renders without making decision-ledger validation depend on unrelated subsystem pages.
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
    }
}
