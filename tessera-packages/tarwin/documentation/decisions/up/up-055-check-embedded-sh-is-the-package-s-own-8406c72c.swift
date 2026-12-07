import DocKit

/// DocKit conversion of `UP-055` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-055 — check-embedded.sh is the package's own freestanding compile gate.", path: "tarwin/decisions/up/up-055-check-embedded-sh-is-the-package-s-own-8406c72c")
enum DecisionUP055CheckEmbeddedShIsThePackage8406C72C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `check-embedded.sh` is the package's own freestanding compile gate. It compiles `TarwinUpdateDigest`, `TarwinUpdateVersion`, `TarwinUpdate` (with the same generated system-call table digest and train window a build uses), `TarwinUpdateAuthority`, `TarwinUpdateDevices`, `TarwinUpdateProcesses` and `TarwinUpdateLive`, with the kernel-package modules they import, in dependency order for aarch64, x64 and rv64, as Embedded Swift with `-no-allocations` and the ISA code-model flags of the soft-reboot probe. Every module is attempted even when one fails, so the log shows the dependency cascade. `TarwinUpdateDrivers`, the hosted target, signing, publication and tools are not in the gate: the first is the update service's user-process bridge and the rest are hosted by definition.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin is Embedded Swift, while the probe linked only the core and authority and SwiftPM's host build cannot prove the no-allocation kernel profile. Devices, processes and live activation are part of the kernel's soft-reboot and update mechanisms, so a regression in them has to be found where the package is changed rather than later in the kernel composition.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2141, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
