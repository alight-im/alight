import DocKit

/// DocKit conversion of `PD-055` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-055 — The Clock, Regulator, Reset and PowerDomain families (drivers/scmi's PlatformServices)…", path: "tarwin/decisions/pd/pd-055-the-clock-regulator-reset-and-powerdomain-families-drivers-cf0b91f6")
enum DecisionPD055TheClockRegulatorResetAndPowerdomainCF0B91F6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `Clock`, `Regulator`, `Reset` and `PowerDomain` families (`drivers/scmi`'s `PlatformServices`) are a controller's resources numbered from zero, as firmware numbers them to the devices that depend on them, and the manager is their only client. A clock has a rate set with a rounding (down, up, closest) and answers the rate it then has; a regulator's levels are signed microvolts; a reset is held, let go, or pulsed whole by the controller; a power domain is on, off, or a state of the controller's own that says whether it retains. Every operation is synchronous: the resource is in the state when the call returns. A resource that does not exist or that the platform keeps from this system is `invalidRequest`, an operation it does not have `unsupported`. Descriptions (name, rates, levels) are read on first use and kept; counts are read at start; nothing is enumerated.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md 14.3 names the families and gives one line each; it defines no operations, and says consumers reach them through `PowerControl`, whose names the manager resolves. Numbering by controller is how device tree (`clocks = <&scmi_clk 3>`) and SCMI itself name resources, so the manager needs no table of its own; reading descriptions lazily keeps start independent of the number of resources (a SoC has hundreds of clocks).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2506, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
