import DocKit

/// DocKit conversion of `EX-164` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-164 — The time service sets UTC through three train-private calls in bank 0x10400…", path: "tarwin/decisions/ex/ex-164-the-time-service-sets-utc-through-three-train-d9cfc736")
enum DecisionEX164TheTimeServiceSetsUtcThroughD9CFC736 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The time service sets UTC through three train-private calls in bank `0x10400` (`extensions.txt`): `Clock.step(clock, utc, errorBound, source)` sets UTC to `utc` nanoseconds since 1970 at once, `Clock.slew(clock, nanoseconds, errorBound, source)` replaces the outstanding correction with a signed number of nanoseconds applied without a discontinuity, and `Clock.leap(clock, kind, startingAtBoot)` smears one leap second (`kind` 0 inserted, 1 deleted) over the 24 hours that start at `startingAtBoot` on the Boot clock. `clock` is a handle to the `Clock` resource carrying `Inspect`; `source` is 1 when the time came from a trusted source and 0 when it was set by hand, and `errorBound` is the service's estimate of the error in nanoseconds (0 unknown). A `source` or `kind` outside those values is `InvalidArgument`; a handle that is not a Resource is `WrongType`; a Resource that is not the registered `Clock` resource, or one without `Inspect`, is `AccessDenied`; a change the clocks cannot take (a slew or a leap while UTC is unset, a leap starting in the past or inside a running smear, any change while the system suspends) is `BadState` and changes nothing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 9.4 and 17.1 give the setting of UTC to the time service through the `Clock` resource and no call of section 10.4 carries it. The three operations are the ones `SystemClocks` has (`stepUTC`, `slewUTC`, `scheduleLeap`), so the 500 ppm bound and the smear stay the kernel's. `source` and `errorBound` are what `RealtimeDetails.synchronised` and `errorBound` (LibTessera section 12) need and only the time service knows.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 954, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
