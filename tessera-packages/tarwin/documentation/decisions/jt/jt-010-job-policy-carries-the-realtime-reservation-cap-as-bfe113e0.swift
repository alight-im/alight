import DocKit

/// DocKit conversion of `JT-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "JT-010 — Job policy carries the realtime reservation cap as optional realtimeLimitPpb: nil is…", path: "tarwin/decisions/jt/jt-010-job-policy-carries-the-realtime-reservation-cap-as-bfe113e0")
enum DecisionJT010JobPolicyCarriesTheRealtimeReservationBFE113E0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Job policy carries the realtime reservation cap as optional `realtimeLimitPpb`: nil is the normalized no-additional-constraint value inherited from the ancestry, while an explicit `UInt64` is bounded by minimum along the ancestry exactly like CPU share and QoS. Zero validly means no deadline reservation; `.max` is a loose explicit ceiling and still cannot widen a finite ancestor. Once stated, a job's own cap is monotonic: a later policy may tighten it but may not reset it to inheritance, even if an ancestor currently masks it. `ProcessStanding` publishes the tightest inherited value as a concrete `UInt64`, with `.max` when no ancestor states a cap.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §12.3 permits a job policy to cap the total deadline-class budget its processes reserve, but the object job tree had no representation for the cap even though it is the authoritative ancestry-narrowing owner of every other job ceiling. Keeping the cap only in the hosted task-core job table split one policy axis across two task representations and left native scheduler admission unable to learn the inherited ceiling. Minimum tightening matches the rule that a child may narrow but never widen a ceiling; no upper bound is imposed because the cap is aggregate job bandwidth, while an individual reservation is still bounded elsewhere by one core. The nil form also preserves the existing job-control ABI, whose policy record has no realtime field: omitting it inherits rather than accidentally requesting the loose `.max` ceiling beneath a finite parent. Tests: `JobTreeTests.testRealtimeLimitIsInheritedAndTightestWins`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3129, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
