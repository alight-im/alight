import DocKit

@DocPage(title: "Boot entropy and the secure element", path: "tarwin/boot/entropy-and-secure-element")
enum BootEntropyAndSecureElementDocumentation {
  static let content: [DocNode] = DocContentBuilder.build {
    DocText(#"""
    Two machine secrets shape the earliest kernel boot: the 64 seed bytes
    the bootloader transferred into the handoff block, and the SoC secure
    element that is the root of trust on platforms with no TPM. Both are
    exact-once resources. The seed has exactly one consumer, and the secure
    element's derivations, counters and sealed slots each move in one
    direction only; the boot package's composition exists to keep it that
    way even when callers fail, retry or race.
    """#)

    DocText("Boot entropy admission and exact-once consumption").docHeading(1).tocID("entropy")
    DocText(#"""
    `BootEntropySeed` is evidence for exactly one consumer, the kernel
    randomness establishment, never a general-purpose random-word store.
    `admitBootEntropy` validates that the immutable handoff block's eight
    entropy words are not all zero: the loader treats its own collection
    failure as terminal, so a zero seed reached the block only through
    corruption or substitution after the loader wrote it. Admission is
    exact-once and required before heap establishment, because dynamic
    kernel composition may not exist on a machine whose randomness was
    never seeded.

    `takeBootEntropySeed` hands the admitted seed to its one consumer. The
    handout moves the secret out of the composition: the returned value is
    the consumer's copy while the composition's fixed storage is erased
    through volatile stores before the handout completes. A second take is
    exact refusal evidence rather than a second copy of the machine's boot
    secret. Control transfer independently refuses evidenceless handoffs
    with no nonzero entropy, so a composition cannot skip admission and
    reach the heap through another path.
    """#)

    DocText("The secure-element mailbox").docHeading(1).tocID("mailbox")
    DocText(#"""
    On a platform with no TPM the secure element is a part implementing
    DICE with monotonic counters and sealed storage, reached through one
    mailbox: a message buffer, its length, a control and a status register,
    one command at a time. The driver allocates nothing and waits a bounded
    time for every answer. Interface version 1 is identified by a fixed
    identity word, and every command, describe, derive, lock derivation,
    attest, counter reads and advances, seal, unseal, slot locking, erase,
    random, is one message whose answer the machine either completes or
    refuses with an exact status.

    The rollback floor uses the part's monotonic counters with the same
    contract as the TPM transport: the counter is read first, one already
    at the version needs no write, and one past it is evidence the boot set
    should have been refused. The DICE composition uses `derive` for the
    domain-separated runtime-measurement chain and locks derivation when
    the boot state's measurements are complete, so later software cannot
    re-derive the boot's identity after the machine has moved on.
    """#)

    DocText("Runtime protected slot state").docHeading(1).tocID("runtime-slot-state")
    DocText(#"""
    The secure element's protected slot object is not a loader-only encoding
    that the running system must reimplement. `SecureElementProtectedSlotStore`
    is the runtime `ProtectedSlotStore` over counter one, while counter zero
    remains the anti-rollback floor read through
    `readSecureElementSecurityFloor` and raised by the confirmed-slot floor
    primitive. Counter one's low nine bits carry the complete typed state:
    active slot, tries and confirmation for both slots, the one-shot recovery
    request and developer mode. Bits nine through fifteen are zero, and the
    upper forty-eight bits count writes. Every state transition is one advance
    to a strictly larger counter value, so replacement is atomic and no older
    state can be put back by anyone.

    A zero generation means the device has never been provisioned and reads as
    no state, exactly as an undefined TPM NV index does. Reserved low bits are
    corruption evidence, but they do not make the monotonic object unusable:
    because a valid write never trusts the old low bits, provisioning or
    repair can still advance the counter to a well-formed state. False write
    acknowledgement is not proof that nothing committed; the ordinary
    selection, confirmation, developer-mode, recovery-request and update-arming
    operations all use fresh persistent readback instead of blind retry.

    `admitSecureElementRootOfTrust` is the capability check before these
    objects are used. Mailbox construction proves the fixed identity, and the
    admission requires a successful interface-version-one description with at
    least the two boot counters. Sealed slots are deliberately not required
    for slot state: the state needs integrity, atomic replacement and replay
    exclusion rather than secrecy. Sealing remains the secure element's
    mechanism for secrets bound to measurement chains.
    """#)

    DocText("Device-tree mailbox admission").docHeading(1).tocID("device-tree-mailbox")
    DocText(#"""
    On flattened-device-tree machines the running kernel does not guess the
    mailbox address or inherit a mutable integer from firmware. Early boot
    scans the complete immutable tree for the unique enabled node whose
    compatible list names `tarwin,secure-element`, reads exactly one register
    tuple in the parent bus geometry, translates that aperture through exact
    ancestor `ranges` evidence and requires it to cover the architectural
    register block and minimum 256-byte message buffer. Disabled, reserved
    and failed nodes are valid absence evidence; two enabled candidates,
    malformed bindings, missing mappings and split translations are exact
    refusal evidence rather than a choice.

    `EarlyBootComposition.admitDeviceTreeSecureElementInterface` binds the
    complete consumed tree bytes against the immutable handoff memory map
    before either answer exists. A positive aperture must also stay outside
    allocator memory. This mirrors the TPM and serial-console rule: deciding
    that no secure element exists is still a machine decision, so valid
    negative evidence is exact-once too. The admitted artifact is only a
    physical base and length. Architecture composition still owns the ordered
    device-memory mapping, mailbox construction, interface-version admission
    and every counter or derivation transaction.

    Scanning is fixed-storage and linear in the immutable tree bytes: it
    copies no strings, allocates no path table, supports nested one-cell and
    two-cell bus translations, and refuses a candidate deeper than sixteen
    nodes or a bus carrying more than four translations as exact unsupported
    evidence. Those bounds are part of early-boot machine validation rather
    than hidden allocation behaviour.
    """#)

    DocText("Why exact-once is the composition's job").docHeading(1).tocID("exact-once")
    DocText(#"""
    Nothing in these primitives is idempotent in a way a caller can repair.
    A seed copied twice is a seed an attacker may read twice; a counter
    incremented twice spends rollback budget the machine cannot refund; a
    derivation repeated after locking is simply absent. Because retries
    after uncertain answers are the normal case on real machines, writes
    commit while their acknowledgements are lost, the composition, not
    each caller, owns the consumption evidence. Every primitive therefore
    distinguishes correctable caller geometry, validated pre-flight, from
    terminal machine uncertainty after the transaction may have committed,
    and the composition refuses reuse of authority rather than exposing a
    second copy.
    """#)
  }
}
