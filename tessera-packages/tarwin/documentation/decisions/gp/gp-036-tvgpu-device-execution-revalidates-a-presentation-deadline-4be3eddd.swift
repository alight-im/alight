import DocKit

/// DocKit conversion of `GP-036` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-036 — TvGpu device execution revalidates a presentation deadline at command consumption using…", path: "tarwin/decisions/gp/gp-036-tvgpu-device-execution-revalidates-a-presentation-deadline-4be3eddd")
enum DecisionGP036TvgpuDeviceExecutionRevalidatesAPresentation4BE3EDDD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TvGpu device execution revalidates a presentation deadline at command consumption using a trusted monotonic timestamp supplied by the device service in the same clock domain as the work interval. The timestamp is never read from the wire command. Consumption before the deadline may execute the synchronous portable command; consumption at or after the deadline is an admission failure that writes no pixels, publishes the exact failed receipt when completion-ring ownership permits, and leaves the client lane's outstanding frame visible for drain. A command admitted before its deadline is not failed retroactively by later clock movement because portable software execution is synchronous within that consumption step.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Ember.md section 21 requires the same work-interval deadline through queueing, encoding and completion workers and says a frame that cannot be presented safely before its deadline fails explicitly, but does not choose where device execution notices expiry. Checking only in the guest encoder would let ring backpressure or scheduling delay turn an already hopeless frame into pixel writes; checking only after execution would make the failure depend on work that should never have run. Because the deadline is monotonic, equality is expired. The synchronous backend has no separate asynchronous execution instant, so admission-time consumption is its exact execution decision point; accelerated backends must make the same check with their own trusted execution timestamp.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2006, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
