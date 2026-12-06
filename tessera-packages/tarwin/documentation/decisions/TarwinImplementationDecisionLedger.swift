import DocKit

/// Context page for the sharded DocKit conversion of the Tarwin implementation
/// decision ledger.
///
/// Individual decision rows live in additive pages below this folder, sharded by
/// decision identifier prefix. The markdown original remains canonical until the
/// DocKit pipeline renders this tree end-to-end; do not delete it yet.
@DocPage(title: "Tarwin implementation decision ledger", path: "tarwin/decisions/ledger")
enum TarwinImplementationDecisionLedger {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Tarwin implementation decisions — 26.11.1").docHeading(1).tocID("source-title")

        DocText(#"""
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
        Every page records its markdown line and ledger section. The eight hexadecimal digits immediately before `.swift` in its filename are the leading eight digits of the SHA-256 digest of the markdown row text used for conversion, excluding its line terminator; the two parts of irregular line 2896 are digested as their separate logical row texts. The digest is conversion provenance, not a replacement for the decision text.
        """#)

        DocText(#"""
        Markdown table delimiters are not decision text. A pipe escaped for the markdown table with a preceding backslash is therefore decoded to the literal vertical bar the table renderer would show, while bitwise-or and concatenation operators written with vertical bars remain inside the decision or reason cell that owns them.
        """#)

        DocText("Shard navigation").docHeading(1).tocID("shard-navigation")

        DocText(#"""
        The links below are derived navigation to the Tarwin row shards. They carry no compressed decision text: each shard page links its row pages in markdown-ledger source order, and every row page preserves the full decision, rationale, references and provenance. The nine-row Tessera implementation decision log is linked directly from its own context page.
        """#)

        DocLink(title: "AA shard — 76 pages", destination: "doc:tarwin/decisions/shards/aa").docListItem()

        DocLink(title: "AC shard — 45 pages", destination: "doc:tarwin/decisions/shards/ac").docListItem()

        DocLink(title: "AH shard — 86 pages", destination: "doc:tarwin/decisions/shards/ah").docListItem()

        DocLink(title: "AR shard — 78 pages", destination: "doc:tarwin/decisions/shards/ar").docListItem()

        DocLink(title: "AX shard — 73 pages", destination: "doc:tarwin/decisions/shards/ax").docListItem()

        DocLink(title: "BO shard — 148 pages", destination: "doc:tarwin/decisions/shards/bo").docListItem()

        DocLink(title: "BR shard — 1 page", destination: "doc:tarwin/decisions/shards/br").docListItem()

        DocLink(title: "DG shard — 1 page", destination: "doc:tarwin/decisions/shards/dg").docListItem()

        DocLink(title: "DV shard — 162 pages", destination: "doc:tarwin/decisions/shards/dv").docListItem()

        DocLink(title: "E2E shard — 4 pages", destination: "doc:tarwin/decisions/shards/e2e").docListItem()

        DocLink(title: "EN shard — 2 pages", destination: "doc:tarwin/decisions/shards/en").docListItem()

        DocLink(title: "EV shard — 1 page", destination: "doc:tarwin/decisions/shards/ev").docListItem()

        DocLink(title: "EX shard — 217 pages", destination: "doc:tarwin/decisions/shards/ex").docListItem()

        DocLink(title: "FZ shard — 47 pages", destination: "doc:tarwin/decisions/shards/fz").docListItem()

        DocLink(title: "GP shard — 84 pages", destination: "doc:tarwin/decisions/shards/gp").docListItem()

        DocLink(title: "HK shard — 24 pages", destination: "doc:tarwin/decisions/shards/hk").docListItem()

        DocLink(title: "HS shard — 17 pages", destination: "doc:tarwin/decisions/shards/hs").docListItem()

        DocLink(title: "HV shard — 37 pages", destination: "doc:tarwin/decisions/shards/hv").docListItem()

        DocLink(title: "IM shard — 59 pages", destination: "doc:tarwin/decisions/shards/im").docListItem()

        DocLink(title: "IP shard — 101 pages", destination: "doc:tarwin/decisions/shards/ip").docListItem()

        DocLink(title: "JT shard — 7 pages", destination: "doc:tarwin/decisions/shards/jt").docListItem()

        DocLink(title: "KC shard — 28 pages", destination: "doc:tarwin/decisions/shards/kc").docListItem()

        DocLink(title: "LD shard — 156 pages", destination: "doc:tarwin/decisions/shards/ld").docListItem()

        DocLink(title: "LT shard — 69 pages", destination: "doc:tarwin/decisions/shards/lt").docListItem()

        DocLink(title: "MM shard — 242 pages", destination: "doc:tarwin/decisions/shards/mm").docListItem()

        DocLink(title: "NET shard — 127 pages", destination: "doc:tarwin/decisions/shards/net").docListItem()

        DocLink(title: "OB shard — 128 pages", destination: "doc:tarwin/decisions/shards/ob").docListItem()

        DocLink(title: "OH shard — 1 page", destination: "doc:tarwin/decisions/shards/oh").docListItem()

        DocLink(title: "PD shard — 134 pages", destination: "doc:tarwin/decisions/shards/pd").docListItem()

        DocLink(title: "PN shard — 73 pages", destination: "doc:tarwin/decisions/shards/pn").docListItem()

        DocLink(title: "PO shard — 1 page", destination: "doc:tarwin/decisions/shards/po").docListItem()

        DocLink(title: "PR shard — 62 pages", destination: "doc:tarwin/decisions/shards/pr").docListItem()

        DocLink(title: "PT shard — 3 pages", destination: "doc:tarwin/decisions/shards/pt").docListItem()

        DocLink(title: "PW shard — 151 pages", destination: "doc:tarwin/decisions/shards/pw").docListItem()

        DocLink(title: "QE shard — 21 pages", destination: "doc:tarwin/decisions/shards/qe").docListItem()

        DocLink(title: "RC shard — 28 pages", destination: "doc:tarwin/decisions/shards/rc").docListItem()

        DocLink(title: "RV shard — 5 pages", destination: "doc:tarwin/decisions/shards/rv").docListItem()

        DocLink(title: "SE shard — 87 pages", destination: "doc:tarwin/decisions/shards/se").docListItem()

        DocLink(title: "ST shard — 87 pages", destination: "doc:tarwin/decisions/shards/st").docListItem()

        DocLink(title: "SW shard — 1 page", destination: "doc:tarwin/decisions/shards/sw").docListItem()

        DocLink(title: "SY shard — 30 pages", destination: "doc:tarwin/decisions/shards/sy").docListItem()

        DocLink(title: "TA shard — 24 pages", destination: "doc:tarwin/decisions/shards/ta").docListItem()

        DocLink(title: "TCP shard — 1 page", destination: "doc:tarwin/decisions/shards/tcp").docListItem()

        DocLink(title: "TH shard — 5 pages", destination: "doc:tarwin/decisions/shards/th").docListItem()

        DocLink(title: "TL shard — 5 pages", destination: "doc:tarwin/decisions/shards/tl").docListItem()

        DocLink(title: "TS shard — 194 pages", destination: "doc:tarwin/decisions/shards/ts").docListItem()

        DocLink(title: "UP shard — 79 pages", destination: "doc:tarwin/decisions/shards/up").docListItem()

        DocLink(title: "VM shard — 79 pages", destination: "doc:tarwin/decisions/shards/vm").docListItem()

        DocText("LibTessera on Tarwin (§31, `libtessera/`)").docHeading(1).tocID("libtessera-section")

        DocText(#"""
        Rows after this heading in the markdown ledger belong to the LibTessera on Tarwin section. Each affected page carries that ledger-section provenance.
        """#)
    }
}
