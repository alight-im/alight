import DocKit

/// DocKit conversion of `AH-024` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-024 — The hosted machine models shadow stacks (ShadowStack.swift); host code itself is not…", path: "tarwin/decisions/ah/ah-024-the-hosted-machine-models-shadow-stacks-shadowstack-swift-f628702f")
enum DecisionAH024TheHostedMachineModelsShadowStacksF628702F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The hosted machine models shadow stacks (`ShadowStack.swift`); host code itself is not protected by one, and `HostedProcessorFeatures.shadowStacks` stays false. A kernel `HostedShadowStack` is return addresses only, one eighth of the kernel stack in whole pages by default, with an inaccessible guard page below and above, and is held by one context at a time: `HostedMachineContext(stack:shadowStack:)` holds it from creation until its entry returns, `selectShadowStack` moves the calling context between stacks and keeps their contents, and a stack another context holds is refused. `shadowCall` records a return address and `shadowReturn` accepts only the newest one; a refused return consumes nothing. Running off either end is reported as the access fault at the guard page (a page fault), a wrong return address or a bad restore token as the shadow-stack exception; `takeShadowStackFault` takes it, so it is a user fault from user origin and a panic from kernel origin. With no stack selected, calls and returns are unchecked. Exception entry does not push onto the modelled shadow stack. A user shadow stack is user pages mapped with `HostedUserAccess.shadowStack`, which cannot be combined with `write`: ordinary user stores and kernel copies fail on them, reads follow `read`. The thread's pointer is a `HostedUserShadowStack` value the kernel saves with the thread. The writers are `userShadowCall`, the restore token of `userShadowSaveToken` (the token's address with bit 0 set), and the kernel's `storeUserShadowWord`; `userShadowRestore` switches to the stack whose intact token is at the named address and zeroes the token, so one of several racing threads switches.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 8.3 and 11.3 give every thread a kernel and a user shadow stack and section 34.1 tests shadow-stack violations, but a host thread has no shadow stack the port can own; without a model no kernel package could run its allocation, switch, violation or call-chain sampling code in a host test. Claiming the feature for host code would offer it weakened (section 1.4 rule 5), so the feature flag stays false and only the kernel's handling is modelled. Guard-page faults are page faults on every architecture; mismatches are the control-protection, GCS or software-check exception.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2032, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
