import DocKit

/// DocKit conversion of `AC-034` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-034 — Every package's on-target probe (tests/<Probe>/run.sh, a freestanding image of the…", path: "tarwin/decisions/ac/ac-034-every-package-s-on-target-probe-tests-probe-d4cb79f4")
enum DecisionAC034EveryPackageSOnTargetProbeD4CB79F4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Every package's on-target probe (`tests/<Probe>/run.sh`, a freestanding image of the package's kernel code run on a QEMU machine or, for unprivileged x64 primitives, on the host processor) is a `probe.*` script entry of `tarwin-host-suites`, filed under the section 34.1 suite it gives evidence for; `registryCoversEveryOnTargetProbeScript` fails when a package adds a probe that is neither an entry nor run by a conformance script that is. The runner starts a script with the shell its first line names (`bash` or `sh`), found on `PATH`. Three outcomes are `not-verified` rather than failures: exit status 77 (the probes' own skip for a host without hardware virtualization or the processor extension under test), exit status 2 (AC-006), and an environment variable the script expands as `${NAME:?}` that the host has not set, which the runner reads from the script and reports as `missing-environment-NAME` without running it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 34.1 names the suites, not how a package's emulator evidence is collected; the probes existed in eleven packages and ran only when their owner remembered them. Reading the shell and the required variables from the script keeps the registry free of a second copy of facts the script already states, and a host that lacks a firmware directory or KVM has observed nothing, which must not read as a kernel failure or as a pass.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2238, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
