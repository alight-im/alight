import DocKit

/// Landed Tarwin evidence supplement for 19035–19052.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 294-380.
/// The strict DocKit pipeline renders this tree end-to-end. The markdown
/// original remains the input ledger for later evidence updates pending the
/// separate tree-wide markdown-retirement migration; do not delete it here.
@DocPage(title: "Tarwin coverage sequences 19035–19052", path: "tarwin/coverage/sequences-19035-19052")
enum CoverageSequence19035To19052 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown("Landed evidence supplement: sequences 19035–19052").docHeading(1).tocID("landed-evidence-supplement-sequences-19035-19052").docAttribute("tarwin.coverage.sequence", "19035-19052").docAttribute("tarwin.coverage.item", "heading").docAttribute("tarwin.coverage.source-lines", "294")

        DocMarkdown(#"""
        The table above remains the milestone summary; this supplement records the Tarwin implementation and harness evidence landed after sequence 19034 without changing the release-blocked status. Documentation-only folds, Tessera user-interface work, Apple-framework compatibility work under `kios/` and non-Tarwin framework or infrastructure work in the same sequence range are not listed as implementation evidence. Test-only corrections are folded only where they change what the evidence proves.
        """#).docAttribute("tarwin.coverage.sequence", "19035-19052").docAttribute("tarwin.coverage.item", "introduction").docAttribute("tarwin.coverage.source-lines", "296-302")

        DocMarkdown(#"""
        Boot-image evidence: TIRA archive validation now requires member payload extents to be independent members in the same bytewise order as the sorted directory. Holes remain inert padding, but a shared byte, an overlapping extent or a later directory entry whose payload moves backwards is not a valid archive even when every directory field is otherwise consistent. This is a host-validated fail-closed artifact rule for boot-set assembly and consumption; it does not add a new boot result.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "19035-19052").docAttribute("tarwin.coverage.item", "evidence-bullet-1").docAttribute("tarwin.coverage.source-lines", "304-310")

        DocMarkdown(#"""
        Nested-hypervisor evidence: the rv64 nested stage-one translation description carries explicit Zicfiss shadow-stack exposure in control bit 18, with higher bits still reserved. Without that evidence the write-without-read leaf encoding remains reserved. With it, the 4 KiB leaf `R=0/W=1/X=0` encoding is shadow-stack memory rather than ordinary write permission: ordinary reads are legal, ordinary writes and instruction fetches fault, and TVISA still has no shadow-stack store form. The walker evidence covers exact permission, reserved-encoding and accessed/dirty behavior in the nested translation model, not a hardware rv64 shadow-stack execution.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "19035-19052").docAttribute("tarwin.coverage.item", "evidence-bullet-2").docAttribute("tarwin.coverage.source-lines", "311-320")

        DocMarkdown(#"""
        Hosted conformance evidence: the recurring hosted kernel conformance gate expanded from nine to twenty-seven fresh hosted kernel compositions. Its population now spans object type/right/signal enforcement and handle lifetime, the IPC channel, port, ring, call, cancellation and peer-death cases, syscall dispatch-origin and user-copy fault isolation, scheduling precedence, fairness and inheritance donation, clock-page and timer-deadline behavior, memory copy-on-write, file mappings and tags, loader image and page integrity, security CPU admission, the A/B fallback, rollback, recovery, soft-reboot and live-update behavior set, and exact CPU limits. The host-suite registry requires the strict index plus one capture per key. This is broader `tarwin-hosted` development evidence, still not native or reference-ISA acceptance.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "19035-19052").docAttribute("tarwin.coverage.item", "evidence-bullet-3").docAttribute("tarwin.coverage.source-lines", "321-332")

        DocMarkdown(#"""
        Input-device evidence: the PS/2 keyboard decoder now reports scan-code-set-2 extended multimedia, browser and application keys as fifteen independent HID Consumer controls, and sleep and wake as HID System controls, while retaining the existing Keyboard/Keypad power, mute and volume usages. Several extended controls can be held with typing or with one another because each has its own report bit. The evidence is behavioral report decoding against the HID descriptor in host tests; it is not physical keyboard or operating-system input-stack evidence.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "19035-19052").docAttribute("tarwin.coverage.item", "evidence-bullet-4").docAttribute("tarwin.coverage.source-lines", "333-340")

        DocMarkdown(#"""
        Hosted user-mode process evidence: `HostProcess` is now the exact child launch beneath hosted tasks. It uses `posix_spawn` with no inherited file descriptors, an empty environment and a clean signal mask and dispositions, starts suspended by default, requires a borrowed bootstrap send right so a child cannot silently enter the parent's bootstrap namespace, lets the owner register the process-exit edge before resumption, reaps without blocking, caches the exact exit or terminating-signal status once, refuses externally reaped process numbers and kills plus reaps an unreaped child when its owner is destroyed. A benchmark compares launch cost beside zero and sixteen unrelated live processes. The same change makes Mach receives reserve the format-zero security trailer even when no audit trailer is requested, so an empty message fits exactly rather than failing as too large. These are hosted macOS process-supervision facts, not proof of the complete guest application launch path.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "19035-19052").docAttribute("tarwin.coverage.item", "evidence-bullet-5").docAttribute("tarwin.coverage.source-lines", "341-354")

        DocMarkdown(#"""
        Reference-VMM network evidence: virtio-net now implements the TCP/IPv6 and ECN offload families exactly in both directions. `GUEST_TSO6`, `GUEST_ECN` and `HOST_ECN` are separate features; receive TSO depends on receive checksum, receive ECN depends on at least one receive TSO family, host ECN depends on at least one host TSO family, and feature negotiation refuses a request missing any dependency before `FEATURES_OK` is accepted. A large TCP packet is given to the guest whole only for its negotiated IP family; an ECN-marked large packet is whole only with the receive ECN feature and is otherwise divided into ordinary segments whose IP headers preserve the marks. The virtio header carries the ECN bit beside the TCP/IPv4 or TCP/IPv6 GSO type, and host-side ECN segmentation descriptions are accepted only when negotiated. The KVM TAP composition uses the host ECN form because its TAP path segments marked large sends byte-exactly; the user-mode NAT still does not carry IPv6 or prove ECN propagation. This is device-model host-test evidence, not a new Linux-guest or physical-network acceptance result.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "19035-19052").docAttribute("tarwin.coverage.item", "evidence-bullet-6").docAttribute("tarwin.coverage.source-lines", "355-370")

        DocMarkdown(#"""
        Harness and CI evidence: continuous-integration object-cache namespaces now carry a fingerprint of the workflow's normative compile and test steps as a distinct `workflowCacheKey` in primary, restore-probe, fallback and save keys for both package and release-product matrices. Package-generation fallbacks may still widen across package generations, but they cannot widen across objects compiled under different validation semantics; unrelated workflow or artifact-plumbing edits no longer needlessly cold-build every package. This strengthens evidence hygiene without itself adding a boot, conformance or performance verdict.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "19035-19052").docAttribute("tarwin.coverage.item", "evidence-bullet-7").docAttribute("tarwin.coverage.source-lines", "371-379")
    }
}
