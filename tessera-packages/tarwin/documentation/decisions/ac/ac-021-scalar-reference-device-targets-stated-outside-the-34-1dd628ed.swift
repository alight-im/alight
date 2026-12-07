import DocKit

/// DocKit conversion of `AC-021` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-021 — Scalar reference-device targets stated outside the §34.2 summary table are absolute…", path: "tarwin/decisions/ac/ac-021-scalar-reference-device-targets-stated-outside-the-34-1dd628ed")
enum DecisionAC021ScalarReferenceDeviceTargetsStatedOutside1DD628ED {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Scalar reference-device targets stated outside the §34.2 summary table are absolute geometric-mean budgets, not optional subsystem measurements. `ipc.service-call-64b-us`, `device.interrupt-wake-us`, `net.loopback-tcp-rr-us` and `boot.soft-reboot-services-us` encode their chapter targets in microseconds (the soft-reboot three seconds is exactly 3,000,000 microseconds), while `net.udp-small-packet-per-core` compares packets per second per core at no less than 95% of Linux with io_uring. These keys supplement rather than replace the §34.2 network benchmark rows.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 16.4, 18.2, 21.6 and 29.3 give numeric targets but do not repeat §34.2's measurement encoding. Section 34.2 defines performance evidence as the geometric mean of ten runs, so scalar latency targets use the same trial discipline with an absolute comparator; converting all time ceilings to microseconds keeps one unit family in the archive. UDP's target is explicitly normalized per core, unlike the aggregate `udp.pps` workload, so it needs a separate unit and budget rather than overloading the §34.2 row.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1587, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
