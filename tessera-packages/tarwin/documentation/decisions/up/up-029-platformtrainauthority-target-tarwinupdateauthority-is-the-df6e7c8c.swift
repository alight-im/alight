import DocKit

/// DocKit conversion of `UP-029` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-029 — PlatformTrainAuthority (target TarwinUpdateAuthority) is the TrainAuthority of a real installation.", path: "tarwin/decisions/up/up-029-platformtrainauthority-target-tarwinupdateauthority-is-the-df6e7c8c")
enum DecisionUP029PlatformtrainauthorityTargetTarwinupdateauthorityIsTheDF6E7C8C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `PlatformTrainAuthority` (target `TarwinUpdateAuthority`) is the `TrainAuthority` of a real installation. A boot set is authenticated by `tarboot`'s own operations with `tarboot`'s arguments (`authenticateBootSetWithBlake3` with the installation's boot-storage driver names, no allowed kernel options and no flags, and `verifyBootSetArchiveSignature` as its archive-signature step), and its claims are the signed configuration's security version and slot and the `system.trfs.root` member; a recovery boot set yields no claims. A train manifest's detached signature is one TSG1 hybrid envelope over `"Tarwin train manifest v1" || NUL || manifest`, verified by `authenticateBootDetachedSignature` against the same enrolled roots, revocation list and trusted instant. A train is admitted when its chain's root is enrolled as Tessera release, or as the user's platform key on a standard installation; device and developer chains never sign a train. The anti-rollback floor is the TPM counter `tarboot` reads (`readTPMSecurityFloor`), read when the authority is made. All verification memory is one caller-provided range; an envelope whose chain does not fit is refused. `TarwinTrainSigning` is the hosted counterpart that signs a manifest and a boot set with a platform key (a self-signed Ed25519 root and the two leaves it issues). The kernel image's own signature (BO-052), train and CPU target are not checked here.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §29.1 says the service 'verifies' a train and §25.5 names who may sign what an installation boots, but no manifest signature format is given. Calling the loader's functions rather than restating its rules means an installed boot set is one `tarboot` authenticates in that slot, and stays so when those rules change. The manifest reuses the boot-set envelope so a device needs one verifier and one trust store; the domain string keeps a signature of one object from authenticating another. The kernel image is admitted by `tarboot` with facts of the next boot (its notes, the machine's features); a boot set that fails there costs one try of the new slot and falls back (§6.5), which is the designed outcome for a bad train.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2115, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
