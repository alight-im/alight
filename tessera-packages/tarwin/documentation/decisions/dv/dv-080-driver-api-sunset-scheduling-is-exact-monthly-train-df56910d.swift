import DocKit

/// DocKit conversion of `DV-080` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-080 — Driver API sunset scheduling is exact monthly train arithmetic.", path: "tarwin/decisions/dv/dv-080-driver-api-sunset-scheduling-is-exact-monthly-train-df56910d")
enum DecisionDV080DriverApiSunsetSchedulingIsExactDF56910D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Driver API sunset scheduling is exact monthly train arithmetic. A target version leaves the binding window at the train twelve months after it, because that train's twelve-version window begins with the following month; the maker-notification month is nine months after the target, exactly three monthly trains before exit. Lifecycle evaluation distinguishes before-notice, the exact notice month, late-but-still-inside-window and outside-window rather than treating a late send as conforming.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §19.4 requires the pipeline to notify makers three months before a version leaves the window, but versions and trains are monthly and the specification does not define day-level release dates. Month-precision scheduling is therefore the exact contract available; inventing a day would make notification depend on train rollout timing the Driver API model does not contain. Computing the exit month directly from the §19.2 window prevents off-by-one interpretation of whether the twelfth month is included. Maker identity, delivery and migration remain pipeline integration obligations.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1804, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
