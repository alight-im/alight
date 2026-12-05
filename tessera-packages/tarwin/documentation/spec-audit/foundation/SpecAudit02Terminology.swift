import DocKit

/// Audit of Tarwin specification section 2.
///
/// Converted from `tessera-packages/tarwin/docs/spec-audit.md` lines
/// 11811 through 11816. The markdown original remains canonical until
/// the DocKit pipeline renders this tree end-to-end; do not delete it yet.
@DocPage(title: "§2 Terminology — Informative", path: "tarwin/spec-audit/foundation/02-terminology")
enum SpecAudit02Terminology {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
                Re-read at 2462 against the sections each term points to (the handle value of §9.3 rule 1 is 8 + 36 + 20 = 64 bits; the ring of Appendix A.4; the probe of §27.1; the boot-critical drivers of §4.2). No term disagrees with its section.
                """#)
    }
}
