import DocKit

/// DocKit conversion of `UP-042` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-042 — The required drivers a train is verified against (§29.1, §33.3; DeviceKit §19.2.3) are…", path: "tarwin/decisions/up/up-042-the-required-drivers-a-train-is-verified-against-4f932a8b")
enum DecisionUP042TheRequiredDriversATrainIs4F932A8B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The required drivers a train is verified against (§29.1, §33.3; DeviceKit §19.2.3) are the DeviceKit manager's report of them. `DeviceKitRequiredDrivers` in the module `TarwinUpdateDrivers` is a `RequiredDriverInventory` over the manager's `[RequiredDriverAPI]`; a driver's identifier in a refusal is its position in that report, and `driver(_:)` turns the refusal's `driverBlocks` back into the package and driver the update service reports, nil when the refusal was made against another report. `installTrain` names the first blocking driver (UP-006); `admission(of:)` is DeviceKit's own `admitTrainUpdate` for the train's Driver API month and lists every blocker for the report to the user (DK-0021). The update's window, DeviceKit's `admitDriverAPI` and the kernel's `inDriverApiWindow` are held to the same answer for every train and driver month by a parity test. The module is for the update service, a process: it is not part of the kernel image.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec has the update service refuse the train and report which driver blocks it, and DeviceKit states drivers by package and driver name while the kernel-side check works on fixed-size values without allocation. Positions in the report bridge the two without hashing names or inventing a second identifier, and three independent statements of the twelve-month window can only stay equal if a test compares them.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2128, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
