import DocKit

@DocPage(title: "Boot slot selection and rollback floor", path: "tarwin/boot/slot-selection")
enum SlotSelectionDocumentation {
  static let content: [DocNode] = DocContentBuilder.build {
    DocText(#"""
    Tarwin carries two normal boot slots and one independently authenticated
    recovery image. Which of them runs is not a firmware variable's opinion:
    it is a durable, authenticated state transition that spends exactly the
    attempts the machine can afford to lose. The slot layer of the boot
    package owns that state machine end to end, from the on-media protected
    record through selection, update arming, runtime confirmation and the
    monotonic anti-rollback floor.
    """#)

    DocText("Protected slot state").docHeading(1).tocID("protected-state")
    DocText(#"""
    `ProtectedSlotConfiguration` is the complete durable record: the active
    normal slot, each slot's attempt counter and confirmation flag, the
    persistent one-shot recovery request and the device developer-mode bit.
    A slot state is structurally valid only while its counter is in 0...3.
    Confirmation means the image in that slot previously completed the
    boot-success proof and may be selected again without spending another
    try; the counter of a confirmed slot is retained as evidence but never
    consumed. Developer mode is set and cleared by the running system alone:
    every boot transition carries it over unchanged, tarboot reads it on
    every boot, and it is measured and reported in the boot information
    block rather than silently shaping the machine.

    The `ProtectedSlotStore` protocol is the exclusive-access boundary.
    Implementations authenticate the complete state before returning it,
    write the complete replacement atomically and durably, and read back the
    persistent value rather than a cache. The protocol grants no authority
    to an unprotected firmware variable and defines no media format itself;
    the TPM NV index transport (`TPMProtectedSlot`) and the encoded object
    form (`EncodedProtectedSlotStore`) are separate proofs.
    """#)

    DocText("Selection spends the attempt before entry").docHeading(1).tocID("selection")
    DocText(#"""
    `selectProtectedBootSlot` chooses the boot target while the caller holds
    exclusive access to the store. A transient recovery request selects
    recovery without touching durable state. A persistent recovery request
    is one-shot: it is consumed before the recovery image may boot, so power
    loss or a requester mistake cannot select recovery forever. An invalid
    active slot or an impossible attempt counter is corruption evidence and
    selects recovery rather than guessing at a normal slot.

    Otherwise the active slot is preferred, falling back to the other normal
    slot when the active one is unconfirmed and exhausted. Unconfirmed slots
    spend exactly one try, and the decrement together with any slot switch
    is persisted and verified by readback before the selected image may be
    entered. The store's readback is proof of persistence rather than a
    cache, so an exact committed readback completes the transition even when
    the write's acknowledgement was lost: the try was provably spent exactly
    once, and treating the machine as uncertain would instead spend another
    try on every later boot attempt. Only a readback that cannot match, which means
    the write genuinely dropped, is uncertain and forbids booting the
    candidate, because blindly retrying the decrement would risk spending
    two tries for one attempt. Recovery is selected when both normal slots
    have exhausted their attempts, so a machine with a protected store
    always has a bootable answer.
    """#)

    DocText("Runtime confirmation").docHeading(1).tocID("confirmation")
    DocText(#"""
    Runtime confirmation is only the durable success transition performed by
    `tessera.init` once the boot has demonstrably succeeded. tarboot never
    marks a slot confirmed: it is the actor that spends tries and, later,
    raises the monotonic floor after authenticating a slot that is already
    confirmed. `EarlyBootComposition.confirmBootSuccess` binds the
    transition into the composition. It reuses the immutable admitted handoff
    rather than accepting a replacement slot value, is ordered after heap
    establishment, and first requires the measured boot-configuration
    artifact whose slot proof binds TBIB to `boot.json`. Only then may the
    protected store be touched for a normal slot; recovery has no normal-slot
    success bit and is rejected before the store is read. Confirmation itself
    remains the store's idempotent durable state machine rather than a second
    composition-owned success bit, including the committed-readback recovery
    required when a store loses a write acknowledgement.
    """#)

    DocText("The monotonic rollback floor").docHeading(1).tocID("floor")
    DocText(#"""
    `advanceConfirmedSlotSecurityFloor` moves the machine's security-version
    floor only for a slot that is structurally valid, confirmed and
    authenticated under the active policy for exactly the boot set it boots.
    A replacement image must not inherit a previous boot set's success flag,
    so confirmation applies to the exact boot set whose security version is
    being floored. Two transports exist with the same contract: the TPM
    monotonic counter (`advanceTPMSecurityFloor` over a platform-created
    counter index) and the SoC secure element's mailbox counter. The secure
    element form reads the counter first: one already at the version needs
    no write, and one past it is evidence the boot set should have been
    refused, so nothing is written either way. A false result after an
    attempted increment never proves the counter unchanged, the write may
    have committed without acknowledgement, so every retry rereads and
    reauthorizes first. The floor never decreases across warm resets, and an
    older authenticated image spends its slot's tries without being entered
    and falls back to the confirmed slot.
    """#)

    DocText("TPM NV transport").docHeading(1).tocID("tpm-transport")
    DocText(#"""
    The TPM form of the protected store is one ordinary platform-created NV
    index whose attributes make the write contract exact: authorization
    write and read, `WRITEALL` so no partial write is implementation-visible,
    `NO_DA` so boot failure counting cannot lock the index out, and no
    orderly flag so a successful write is synchronous. The public-data proof
    validates the complete readback, index, name algorithm, attributes,
    size and written bit, before one byte of slot state is believed, and
    command buffers are cleared after use because the transport boundary is
    shared machine state rather than scratch the caller owns.

    `TPMProtectedSlotByteStore` is the runtime form of that transport. It
    borrows the exclusively owned runtime `TpmPort` and binds installation
    policy's pinned index, public-area name and authValue into fixed storage,
    then adapts the authenticated object to `EncodedProtectedSlotStore`. The
    adapter is not a cache, a retry loop or a second TPM path: every state
    transition still performs the complete public-area proof and exactly one
    read or write transaction, while measurement, entropy and anti-rollback
    operations continue through the same serialized port. Its fixed command
    shape is independent of slot history, and an uncertain write outcome is
    resolved only by the selection layer's fresh persistent readback.
    """#)
  }
}
