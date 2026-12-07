import DocKit

/// DocKit conversion of `GP-062` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-062 — By the user's direction of 2026-12-04, Tarwin's GPU driver contract is KMetal…", path: "tarwin/decisions/gp/gp-062-by-the-user-s-direction-of-2026-12-eee734f0")
enum DecisionGP062ByTheUserSDirectionOfEEE734F0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        By the user's direction of 2026-12-04, Tarwin's GPU driver contract is KMetal (`kios/KMetal`, whose driver protocol `MTL4Driver` has hardware families with a `Kernel/Tarwin/` adapter each); "Ember" is superseded. Every reference to Ember in section 22 is read as KMetal: rule 3 of section 22.1 (process GPU address spaces), section 22.4 (presentation deadlines as work-interval deadlines), and with them the rows that hand section 22 its work (the section 1.2 document table, the section 4.2 ownership row for command encoding, the user-mode queue row of section 10.4, the address-space rows of sections 13.9 and A.2, shared virtual addressing in section 13.12, the section 34.1 GPU suite and milestone W4's exit in section 36.2, "KMetal on the paravirtual GPU"). The spec text still says Ember in all of those places and is not edited here; the spec-audit ledger follows. Three things keep their old spelling for now. (1) A citation `Ember.md section N` stays wherever a rule is taken from that document, because the rule's text exists nowhere else yet: the document is cited as the statement of the driver contract's rules (user-mode queues 29.4, address spaces 8 and 29.3, shared events 11 and 12, presentation 13, 14 and 21, entitlements 32), not as the name of the API. (2) The entitlement family `tessera.ember.*` (section 25.4, `TarwinEntitlement.ember` in `tarwin-object` and `tarwin-security`), DeviceKit's `ember` client class (`tarwin-device`) and the conformance case identifiers (`device.ember-paravirtual-gpu`, `tvmm.tvgpu-ember`, `tvmm.ember-*`) are signed-note, wire and ledger names owned outside the GPU package; the GPU code keeps calling them by the names their owners export until those change. (3) `TARWIN-CHANGES.md` and earlier rows of this file are history. The API surface that was named Ember is renamed in the same change: the package `tessera-packages/ember` is now `tarwin/tarwin-gpu/kmetal-driver` (modules `TarwinKMetal` and `TarwinKMetalTvGpu`, types `KMetalContext`, `KMetalTextureTable`, `KMetalSharedEvent`, `KMetalPresentationQueue`, `KMetalPresentationBackend`, `KMetalExportedPresentation`, `KMetalEventFence`, `KMetalTvGpuPresentation`), and `ember/ember-tarwin` is `kmetal-driver/tarwin-fence` (module `TarwinKMetalFence`, type `KMetalTarwinFence`). Behavior is unchanged; GP-041 and GP-061 describe these types under their former names. The modules are the Tarwin side of the contract, what a KMetal family's `Kernel/Tarwin/` adapter is written against, and they import no Kios framework.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The direction is the user's. The module names begin with `Tarwin` and not with `KMetal` because nothing outside `kios/` may import a K framework or depend on one (workspace rule "K-framework boundary"): a module outside `kios/` called `KMetal…` would make every import of it look like one, and a tarwin package depending on `kios/KMetal` would be one. The dependency therefore runs the other way, from KMetal's Tarwin adapters to these modules. The types carry the `KMetal` prefix because they are that contract's objects, and a prefix is not an import. The package moved under `tarwin-gpu` because it is no longer an API of its own beside the kernel but the kernel-facing half of one that lives in `kios/`. Renaming the entitlement family or the case identifiers here would change a signed-note name and the acceptance ledger from a package that owns neither.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2674, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
