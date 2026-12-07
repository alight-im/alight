import DocKit

/// Conceptual contract of hosted user-copy validation: tarwin-security's
/// bounded copy gate runs over real hosted user-access controls, interrupt
/// masking and executable user memory rather than a scripted boolean window.
@DocPage(title: "Hosted user-copy validation", path: "tarwin/arch-hosted/user-copy-validation")
enum HostedUserCopyValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A kernel copy to or from user memory is not permission to leave user memory permanently accessible. The copy gate must open exactly the architectural user-access window around a bounded copy, mask interruptions that could otherwise observe or extend that window, and restore the CPU's prior control and interrupt state on success and failure alike. A stub that flips a Boolean in the adapter proves the shape of a call, not the behavior the kernel depends on. `HostedUserCopyGate` therefore changes the hosted machine's real execution controls while `HostedUserCopy` performs the byte access through the active user address space.
        """#)

        DocText("The window is architectural state").docHeading(1).tocID("architectural-window")

        DocText(#"""
        The hosted CPU model carries supervisor user-access prevention, user execute-never, branch-target and pointer-signing controls as machine state. The production gate clears only user-access prevention inside the copy body, never the other controls the caller already held. Evidence inside the copy observes interrupts masked and the exact control set open; evidence after it observes the original control set restored. The copied word is then read back through the same hosted user-memory path, so a window that never reached real memory cannot pass as a successful copy.
        """#)

        DocText("Failure and refusal are part of the contract").docHeading(1).tocID("failure-refusal")

        DocText(#"""
        A copy body answering failure still closes the window and restores interrupts. A nested copy is `busy` rather than a second open that could confuse restoration ownership. A malformed range — in particular one whose kernel range lies in user memory — is refused before the window opens and before the copy body can run. Off-CPU copies fail at the opening edge because there is no CPU whose control state the gate could honestly borrow. These are behavioral properties of the production composition, not test conveniences.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        The supplemental conformance row `hosted.security.user-copy-gate` binds production copies to the hosted controls behaviorally: successful and failed copies restore user-access control and interrupt state, nested copies are busy, malformed kernel ranges never open the window, and copied bytes reach real user memory. This is hosted development evidence. It does not replace user-access prevention, tagged-memory or speculative-access validation on the reference processors, where the same boundary must be proved against architectural exception and speculation behavior.
        """#)
    }
}
