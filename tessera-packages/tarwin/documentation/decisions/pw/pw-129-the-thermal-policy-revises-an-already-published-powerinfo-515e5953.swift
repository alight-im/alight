import DocKit

/// DocKit conversion of `PW-129` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-129 — The thermal policy revises an already published PowerInfo sample rather than publishing a whole replacement.", path: "tarwin/decisions/pw/pw-129-the-thermal-policy-revises-an-already-published-powerinfo-515e5953")
enum DecisionPW129TheThermalPolicyRevisesAnAlready515E5953 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The thermal policy revises an already published PowerInfo sample rather than publishing a whole replacement. `PowerPageWriter.publishThermalState` reads the serialized writer's last valid record, substitutes only the thermal band, CPU throttle and update time, validates the result and publishes it; `PowerPageWriter.publishThermalEvaluation` in `TarwinThermal` supplies the evaluation's fail-closed visible band. Before a valid baseline sample, or for an out-of-range throttle or regressing Boot time, the operation changes nothing and does not notify. The composition chooses how the machine-wide CPU throttle is derived from the per-cluster values.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 26.4 rule 2 says processes see the thermal state, while the PowerInfo record also carries power-service facts the thermal kernel does not own. Reconstructing a whole sample in the thermal path would either erase those facts or require the kernel to invent them; handing every writer independent whole-record access would make lost updates a composition bug waiting to happen. The page's writer is already serialized, so revision at that single producer is atomic with publication and preserves the existing sequence/notify protocol. Deriving the machine-wide throttle cannot be fixed inside the thermal package because only the composition knows the machine's cluster weighting and reporting policy.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3094, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
