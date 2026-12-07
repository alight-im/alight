import DocKit

/// DocKit conversion of `BO-034` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-034 — Boot-set early images are admitted as native code after whole-archive authentication…", path: "tarwin/decisions/bo/bo-034-boot-set-early-images-are-admitted-as-native-f4a63ec2")
enum DecisionBO034BootSetEarlyImagesAreAdmittedF4A63EC2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Boot-set early images are admitted as native code after whole-archive authentication and before measurement. `tessera.init` and `devicekit.manager` must be system-profile executables (profile 1, kind 0) with entry points, `LibTessera` a system-profile framework (1, 1) without an entry point, and every required boot-device driver a driver-profile driver (2, 3) with an entry point. Each must be an unfinalized Tessera-profile ELF for the admitted machine whose target-feature and `svec` requirements are supported; validation order is init, DeviceKit manager, LibTessera, then drivers in boot order. The kernel is excluded because measured-kernel installation applies the stricter section 7.5 kernel-profile rules.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.3 requires everything in the boot set to be native, unfinalized code for the device CPU target but does not assign the profile/kind pairs or say where in tarboot's proof order this is enforced. Tarwin's image notes already encode role shape, so checking them after authentication prevents unauthenticated bytes from driving ELF validation, while checking before measurement ensures a boot set measurement always denotes images satisfying the boot contract. This is admission of boot-set composition only; the kernel loader still performs per-image signature, entitlement, train, import-binding and page-in validation when it starts those images.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 306, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
