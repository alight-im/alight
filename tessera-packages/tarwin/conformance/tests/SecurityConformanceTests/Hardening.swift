import TarwinSecurity
import Testing

// §34.1 security suite: the exploit-mitigation decisions that are examinable
// without hardware. W^X and the executable-producer boundary (Tarwin.md
// sections 7.4 and 25.3, diagnostic TARWIN-S0003), mandatory CPU admission
// (section 5.1, TARWIN-B0004), all-or-nothing boot hardening (sections
// 25.1-25.2), the train-versioned speculation table (section 25.8) and key
// isolation. These are mechanism conformance pins: the attack executions of
// the suite (ROP/JOP chains, shadow-stack violation, kernel access to user
// memory) remain on-target acceptance work.

private func rights(_ w: Bool, _ x: Bool, _ u: Bool) -> MappingRights {
  MappingRights(writable: w, executable: x, user: u)
}

@Test func securityWritableExecutableMappingExistsInNoRole() {
  for role in [
    PageRole.anonymous, .signedImageCode, .sealedCompileCode, .kernelCode, .kernelData,
    .pageTable, .protectedRecord, .guestRam, .deviceMemory,
  ] {
    for user in [true, false] {
      #expect(!mappingAllowed(role, rights(true, true, user)))
    }
  }
}

@Test func securityExecutableUserMappingOnlyFromAuthorizedProducers() {
  let rx = rights(false, true, true)
  // Section 7.4: only the loader's authenticated image pages and compile-
  // service sealed objects produce executable user mappings.
  #expect(userExecutableMappingAllowed(
    role: .signedImageCode, wanted: rx, source: .kernelLoaderAuthenticatedImage))
  #expect(userExecutableMappingAllowed(
    role: .sealedCompileCode, wanted: rx, source: .compileServiceSealedObject))
  // Producer evidence never rescues the wrong role, and ordinary or guest
  // memory never becomes host-executable at all.
  #expect(!userExecutableMappingAllowed(
    role: .anonymous, wanted: rx, source: .kernelLoaderAuthenticatedImage))
  #expect(!userExecutableMappingAllowed(
    role: .signedImageCode, wanted: rx, source: .ordinaryMemory))
  #expect(!userExecutableMappingAllowed(
    role: .guestRam, wanted: rx, source: .hypervisorGuestMemory))
  #expect(!userExecutableMappingAllowed(
    role: .anonymous, wanted: rx, source: .ordinaryMemory))
  // A writable-and-executable request is refused no matter the producer.
  #expect(!userExecutableMappingAllowed(
    role: .signedImageCode, wanted: rights(true, true, true),
    source: .kernelLoaderAuthenticatedImage))
  // Kernel-executable user-invisible mappings are not user code production.
  #expect(!userExecutableMappingAllowed(
    role: .signedImageCode, wanted: rights(false, true, false),
    source: .kernelLoaderAuthenticatedImage))
}

@Test func securityProtectionChangeNeverAddsExecuteAndNeverMakesCodeWritable() {
  let ro = rights(false, false, true)
  let rx = rights(false, true, true)
  let rw = rights(true, false, true)
  // Narrowing rearrangements of data permissions are fine.
  #expect(userMappingProtectionChangeAllowed(
    role: .anonymous, current: rw, requested: ro, source: .ordinaryMemory))
  // Adding execute authority is producer work; a protection change is never
  // a producer even when the caller carries the image's original evidence.
  #expect(!userMappingProtectionChangeAllowed(
    role: .signedImageCode, current: ro, requested: rx, source: .kernelLoaderAuthenticatedImage))
  #expect(!userMappingProtectionChangeAllowed(
    role: .sealedCompileCode, current: rw, requested: rx, source: .compileServiceSealedObject))
  // Once executable, a mapping cannot gain write authority while executable.
  #expect(!userMappingProtectionChangeAllowed(
    role: .signedImageCode, current: rx, requested: rights(true, true, true),
    source: .kernelLoaderAuthenticatedImage))
  // Dropping execute authority is permitted; the result is ordinary data.
  #expect(userMappingProtectionChangeAllowed(
    role: .signedImageCode, current: rx, requested: ro, source: .kernelLoaderAuthenticatedImage))
}

@Test func securityGatedWriterNarrowsRightsAndNeverWidens() {
  #expect(protectedWriteAllowed(
    .handleRights, role: .protectedRecord, mapping: rights(false, false, false),
    oldRights: 0b111, newRights: 0b010))
  #expect(!protectedWriteAllowed(
    .handleRights, role: .protectedRecord, mapping: rights(false, false, false),
    oldRights: 0b010, newRights: 0b011))
  #expect(!protectedWriteAllowed(
    .entitlementRecord, role: .protectedRecord, mapping: rights(false, false, false),
    oldRights: 0, newRights: 1))
  // Widening to exactly the same set is narrowing's fixed point and passes.
  #expect(protectedWriteAllowed(
    .entitlementRecord, role: .protectedRecord, mapping: rights(false, false, false),
    oldRights: 0b101, newRights: 0b101))
}

@Test func securityGatedWriterValidationFailureWritesNothing() {
  var writer = GatedWriter()
  var order: [String] = []
  let outcome = writer.write(
    validate: {
      order.append("validate")
      return false
    },
    maskInterrupts: { order.append("mask") },
    openAlias: {
      order.append("open")
      return true
    },
    writeBytes: {
      order.append("write")
      return true
    },
    closeAlias: {
      order.append("close")
      return true
    },
    unmaskInterrupts: { order.append("unmask") }
  )
  #expect(outcome == .invalid)
  // Mask first, validate inside the alias, no write ever happens, close and
  // unmask still run so the machine returns to its pre-write state.
  #expect(order == ["mask", "open", "validate", "close", "unmask"])
}

@Test func securityGatedWriterCloseFailureIsFatalAndNeverUnmasks() {
  var writer = GatedWriter()
  var order: [String] = []
  let outcome = writer.write(
    validate: { true },
    maskInterrupts: { order.append("mask") },
    openAlias: { true },
    writeBytes: { true },
    closeAlias: {
      order.append("close")
      return false
    },
    unmaskInterrupts: { order.append("unmask") }
  )
  #expect(outcome == .aliasCloseFailed)
  // A close failure leaves a writable alias to protected data possibly
  // published: interrupts stay masked and the write is not a success. The
  // writer stays busy so nothing races the unknown alias state.
  #expect(!order.contains("unmask"))
  let after = writer.write(
    validate: { true }, maskInterrupts: {}, openAlias: { true }, writeBytes: { true },
    closeAlias: { true }, unmaskInterrupts: {})
  #expect(after == .busy)
}

@Test func securityGatedWriterOpenFailureNeverValidatesNorWrites() {
  var writer = GatedWriter()
  var validated = false
  var written = false
  let outcome = writer.write(
    validate: {
      validated = true
      return true
    },
    maskInterrupts: {},
    openAlias: { false },
    writeBytes: {
      written = true
      return true
    },
    closeAlias: { true },
    unmaskInterrupts: {})
  #expect(outcome == .aliasOpenFailed)
  #expect(!validated)
  #expect(!written)
  // The writer recovers: the alias never opened, so a later write proceeds.
  let retry = writer.write(
    validate: { true }, maskInterrupts: {}, openAlias: { true }, writeBytes: { true },
    closeAlias: { true }, unmaskInterrupts: {})
  #expect(retry == .written)
}
