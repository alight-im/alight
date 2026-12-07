import DocKit

/// Context page for the sharded DocKit conversion of the Tarwin implementation
/// decision ledger.
///
/// Individual decision rows live in additive pages below this folder, sharded by
/// decision identifier prefix. The markdown original remains canonical until the
/// coordinated markdown-retirement migration; do not delete it yet.
@DocPage(title: "Tarwin implementation decision ledger", path: "tarwin/decisions/ledger")
enum TarwinImplementationDecisionLedger {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Tarwin implementation decisions — 26.11.1").docHeading(1).tocID("source-title")

        DocMarkdown(#"""
        TW-001 through TW-023 in [Appendix B](../../tessera/roadmap/Tarwin.md) remain normative. These choices resolve implementation details; none is a conformance waiver.
        """#)

        DocText("Conversion shape").docHeading(1).tocID("conversion-shape")

        DocText(#"""
        Each logical row of the markdown ledger is converted to its own DocKit page beneath this folder. Pages are sharded by decision identifier prefix and named with a short content digest, so later ledger additions are new files rather than edits to a shared monolithic page. Rows whose identifiers repeat in the markdown remain distinct pages in source order. Structurally irregular source rows are preserved with explicit provenance rather than repaired by inventing missing text.
        """#)

        DocText(#"""
        The converted Tarwin ledger holds 3,091 decision pages: 2,138 rows in the main section and 953 logical rows in the LibTessera section. The LibTessera count is one greater than its 952 row-start lines because ledger line 2896 contains both the truncated OB-091 row and the embedded PD-133 row. The repeated identifiers are SY-001, AR-045 and RC-014; each occurrence remains a distinct page with its source-order ordinal in its provenance.
        """#)

        DocText(#"""
        The headed markdown columns are Id, Decision and Reason. Some source rows carry additional unheaded columns, including specification references, evidence references, rejected alternatives, ledger status or additional implementation rationale; those cells are preserved as separate content on the affected decision pages. Test and evidence references embedded in reason cells remain verbatim in those cells.
        """#)

        DocText(#"""
        Every page records its markdown line and ledger section. The eight hexadecimal digits immediately before `.swift` in its filename are the leading eight digits of the SHA-256 digest of the raw markdown row bytes used for conversion, excluding the line terminator and before decoding table escapes; the two parts of irregular line 2896 are digested as their separate logical row bytes. The digest is conversion provenance, not a replacement for the decision text.
        """#)

        DocText(#"""
        Markdown table delimiters are not decision text. A pipe escaped for the markdown table with a preceding backslash is therefore decoded to the literal vertical bar the table renderer would show, while bitwise-or and concatenation operators written with vertical bars remain inside the decision or reason cell that owns them.
        """#)

        DocText("Conversion integrity").docHeading(1).tocID("conversion-integrity")

        DocText(#"""
        The conversion-integrity page records the fidelity rules, irregular source rows, digest scheme, repeatable render gate and verification evidence for both decision ledgers without replacing their row pages.
        """#)

        DocLink(title: "Decision ledger conversion integrity", destination: "doc:tarwin/decisions/conversion-integrity").docListItem()

        DocText("Shard navigation").docHeading(1).tocID("shard-navigation")

        DocText(#"""
        The links below are derived navigation to the Tarwin row shards. They carry no compressed decision text: each shard page links its row pages in markdown-ledger source order, and every row page preserves the full decision, rationale, references and provenance. Their labels deliberately omit volatile page counts so a later row addition changes only its additive row page and owning shard navigation, not this ledger context. The nine-row Tessera implementation decision log is linked directly from its own context page.
        """#)

        DocLink(title: "AA shard", destination: "doc:tarwin/decisions/shards/aa").docListItem()

        DocLink(title: "AC shard", destination: "doc:tarwin/decisions/shards/ac").docListItem()

        DocLink(title: "AH shard", destination: "doc:tarwin/decisions/shards/ah").docListItem()

        DocLink(title: "AR shard", destination: "doc:tarwin/decisions/shards/ar").docListItem()

        DocLink(title: "AX shard", destination: "doc:tarwin/decisions/shards/ax").docListItem()

        DocLink(title: "BO shard", destination: "doc:tarwin/decisions/shards/bo").docListItem()

        DocLink(title: "BR shard", destination: "doc:tarwin/decisions/shards/br").docListItem()

        DocLink(title: "DG shard", destination: "doc:tarwin/decisions/shards/dg").docListItem()

        DocLink(title: "DV shard", destination: "doc:tarwin/decisions/shards/dv").docListItem()

        DocLink(title: "E2E shard", destination: "doc:tarwin/decisions/shards/e2e").docListItem()

        DocLink(title: "EN shard", destination: "doc:tarwin/decisions/shards/en").docListItem()

        DocLink(title: "EV shard", destination: "doc:tarwin/decisions/shards/ev").docListItem()

        DocLink(title: "EX shard", destination: "doc:tarwin/decisions/shards/ex").docListItem()

        DocLink(title: "FZ shard", destination: "doc:tarwin/decisions/shards/fz").docListItem()

        DocLink(title: "GP shard", destination: "doc:tarwin/decisions/shards/gp").docListItem()

        DocLink(title: "HK shard", destination: "doc:tarwin/decisions/shards/hk").docListItem()

        DocLink(title: "HS shard", destination: "doc:tarwin/decisions/shards/hs").docListItem()

        DocLink(title: "HV shard", destination: "doc:tarwin/decisions/shards/hv").docListItem()

        DocLink(title: "IM shard", destination: "doc:tarwin/decisions/shards/im").docListItem()

        DocLink(title: "IP shard", destination: "doc:tarwin/decisions/shards/ip").docListItem()

        DocLink(title: "JT shard", destination: "doc:tarwin/decisions/shards/jt").docListItem()

        DocLink(title: "KC shard", destination: "doc:tarwin/decisions/shards/kc").docListItem()

        DocLink(title: "LD shard", destination: "doc:tarwin/decisions/shards/ld").docListItem()

        DocLink(title: "LT shard", destination: "doc:tarwin/decisions/shards/lt").docListItem()

        DocLink(title: "MM shard", destination: "doc:tarwin/decisions/shards/mm").docListItem()

        DocLink(title: "NET shard", destination: "doc:tarwin/decisions/shards/net").docListItem()

        DocLink(title: "OB shard", destination: "doc:tarwin/decisions/shards/ob").docListItem()

        DocLink(title: "OH shard", destination: "doc:tarwin/decisions/shards/oh").docListItem()

        DocLink(title: "PD shard", destination: "doc:tarwin/decisions/shards/pd").docListItem()

        DocLink(title: "PN shard", destination: "doc:tarwin/decisions/shards/pn").docListItem()

        DocLink(title: "PO shard", destination: "doc:tarwin/decisions/shards/po").docListItem()

        DocLink(title: "PR shard", destination: "doc:tarwin/decisions/shards/pr").docListItem()

        DocLink(title: "PT shard", destination: "doc:tarwin/decisions/shards/pt").docListItem()

        DocLink(title: "PW shard", destination: "doc:tarwin/decisions/shards/pw").docListItem()

        DocLink(title: "QE shard", destination: "doc:tarwin/decisions/shards/qe").docListItem()

        DocLink(title: "RC shard", destination: "doc:tarwin/decisions/shards/rc").docListItem()

        DocLink(title: "RV shard", destination: "doc:tarwin/decisions/shards/rv").docListItem()

        DocLink(title: "SE shard", destination: "doc:tarwin/decisions/shards/se").docListItem()

        DocLink(title: "ST shard", destination: "doc:tarwin/decisions/shards/st").docListItem()

        DocLink(title: "SW shard", destination: "doc:tarwin/decisions/shards/sw").docListItem()

        DocLink(title: "SY shard", destination: "doc:tarwin/decisions/shards/sy").docListItem()

        DocLink(title: "TA shard", destination: "doc:tarwin/decisions/shards/ta").docListItem()

        DocLink(title: "TCP shard", destination: "doc:tarwin/decisions/shards/tcp").docListItem()

        DocLink(title: "TH shard", destination: "doc:tarwin/decisions/shards/th").docListItem()

        DocLink(title: "TL shard", destination: "doc:tarwin/decisions/shards/tl").docListItem()

        DocLink(title: "TS shard", destination: "doc:tarwin/decisions/shards/ts").docListItem()

        DocLink(title: "UP shard", destination: "doc:tarwin/decisions/shards/up").docListItem()

        DocLink(title: "VM shard", destination: "doc:tarwin/decisions/shards/vm").docListItem()

        DocText("LibTessera on Tarwin (§31, `libtessera/`)").docHeading(1).tocID("libtessera-section")

        DocText(#"""
        Rows after this heading in the markdown ledger belong to the LibTessera on Tarwin section. Each affected page carries that ledger-section provenance.
        """#)
    }
}
