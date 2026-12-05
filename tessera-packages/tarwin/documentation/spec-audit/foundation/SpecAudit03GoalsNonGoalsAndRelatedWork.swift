import DocKit

/// Audit of Tarwin specification section 3.
///
/// Converted from `tessera-packages/tarwin/docs/spec-audit.md` lines
/// 11818 through 11824. The markdown original remains canonical until
/// the DocKit pipeline renders this tree end-to-end; do not delete it yet.
@DocPage(title: "§3 Goals, non-goals and related work — Informative", path: "tarwin/spec-audit/foundation/03-goals-non-goals-and-related-work")
enum SpecAudit03GoalsNonGoalsAndRelatedWork {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
                The goals are measured by section 34.2; see §34. §3.2 re-read at 2462: a search of the kernel packages' sources for a module loader finds none, and hook points are registered once at start (`tarwin-probe/Sources/TarwinProbe/HookPoint.swift:239`); the only system-call table is LibTessera's (`tarwin-syscall`, see §10).
                """#)
    }
}
