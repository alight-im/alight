import KCore
import Tarboot
import TarwinBoot

// The payload's root of trust (Tarwin.md section 5.2): a TPM 2.0 behind a
// TIS window, or a SoC secure element implementing DICE behind its mailbox
// (decision BO-080). The boot sequence asks this for entropy, the protected
// slot state, the anti-rollback floor and the measurement, and does not
// know which of the two answers.

typealias PayloadTPM = TPMFIFO<TISWindow>

/// A secure element's mailbox behind a memory-mapped window.
struct ElementWindow: SecureElementRegisters {
  let base: UInt64
  mutating func load(_ offset: UInt32) -> UInt32 { mmioRead32(base + UInt64(offset)) }
  mutating func store(_ offset: UInt32, _ value: UInt32) { mmioWrite32(base + UInt64(offset), value) }
  // Each look at the status register is a device access; that is the wait.
  mutating func pause() {}
}

typealias PayloadElement = SecureElementMailbox<ElementWindow>

/// The protected slot state wherever this machine's root of trust keeps it.
enum PayloadSlotStore: ProtectedSlotStore {
  case tpm(EncodedProtectedSlotStore<SoCProtectedSlotBytes<PayloadTPM>>)
  case element(SoCSecureElementSlotStore<ElementWindow>)

  mutating func read() -> ProtectedSlotConfiguration? {
    switch self {
    case .tpm(var store):
      let state = store.read()
      self = .tpm(store)
      return state
    case .element(var store):
      let state = store.read()
      self = .element(store)
      return state
    }
  }

  mutating func write(_ configuration: ProtectedSlotConfiguration) -> Bool {
    switch self {
    case .tpm(var store):
      let written = store.write(configuration)
      self = .tpm(store)
      return written
    case .element(var store):
      let written = store.write(configuration)
      self = .element(store)
      return written
    }
  }
}

enum PayloadRoot {
  case tpm(UnsafeMutablePointer<PayloadTPM>)
  case element(UnsafeMutablePointer<PayloadElement>)

  /// The root of trust the device tree names, started. A machine with
  /// neither is refused (section 5.2); a TPM is used where both are there.
  static func open(
    _ tree: PhysicalBytes, _ console: Console, _ arena: UnsafeMutablePointer<Arena>
  ) -> PayloadRoot {
    guard let scratch = arena.pointee.bytes(4096) else { halt(console, "out of working memory") }
    if let window = socDeviceWindow(tree, compatible: "tcg,tpm-tis-mmio") {
      guard let storage = arena.pointee.array(PayloadTPM.self, 1),
        let opened = PayloadTPM(
          registers: TISWindow(base: window.base), scratch: scratch, pollLimit: 20_000_000)
      else { refuseMachine(console, "no TPM 2.0 root of trust") }
      storage.initializeElement(at: 0, to: opened)
      guard let tpm = storage.baseAddress, startSoCTPM(&tpm.pointee) else {
        refuseMachine(console, "the TPM did not start")
      }
      return .tpm(tpm)
    }
    guard let window = socDeviceWindow(tree, compatible: "tarwin,secure-element"),
      window.length >= UInt64(SecureElementRegister.buffer) + 256,
      let storage = arena.pointee.array(PayloadElement.self, 1),
      let opened = PayloadElement(
        registers: ElementWindow(base: window.base),
        scratch: UnsafeMutableRawBufferPointer(
          rebasing: scratch[..<min(4096, Int(window.length) - Int(SecureElementRegister.buffer))]),
        pollLimit: 20_000_000)
    else { refuseMachine(console, "no TPM 2.0 or DICE secure element root of trust") }
    storage.initializeElement(at: 0, to: opened)
    guard let element = storage.baseAddress, socSecureElementIsRootOfTrust(&element.pointee)
    else { refuseMachine(console, "the secure element is not a root of trust") }
    return .element(element)
  }

  func entropy32(into sample: inout InlineArray<32, UInt8>) -> Bool {
    switch self {
    case .tpm(let tpm): readTPMEntropy32(&tpm.pointee, into: &sample)
    case .element(let element): element.pointee.entropy32(into: &sample)
    }
  }

  /// Section 5.2 evidence for the rollback-counter row: read the floor object
  /// itself before admission rather than inferring capability from transport
  /// startup. The value is read again when anti-rollback uses it.
  func monotonicCounterEvidence() -> Bool {
    securityFloor() != nil
  }

  /// Section 5.2 evidence for the sealed-storage row: prove that the exact
  /// protected-slot object exists and answers before the platform token is
  /// issued. On a TPM the pinned public area and complete 16-byte object are
  /// validated without exposing or changing authorization; on a secure
  /// element the counter transport itself answers.
  func sealedStorageEvidence() -> Bool {
    switch self {
    case .tpm(let tpm):
      let none = UnsafeRawBufferPointer(start: UnsafeRawPointer(tpm), count: 0)
      guard var bytes = SoCProtectedSlotBytes(port: tpm, authorization: none) else { return false }
      var sample = InlineArray<16, UInt8>(repeating: 0)
      return bytes.read(into: &sample)
    case .element(let element):
      return element.pointee.counter(socSecureElementSlotCounter) != nil
    }
  }

  func slotStore() -> PayloadSlotStore? {
    switch self {
    case .tpm(let tpm):
      let none = UnsafeRawBufferPointer(start: UnsafeRawPointer(tpm), count: 0)
      return SoCProtectedSlotBytes(port: tpm, authorization: none).map {
        .tpm(EncodedProtectedSlotStore(backend: $0))
      }
    case .element(let element): return .element(SoCSecureElementSlotStore(element: element))
    }
  }

  /// Section 6.5 rule 3: the floor no boot set may be below.
  func securityFloor() -> UInt64? {
    switch self {
    case .tpm(let tpm):
      guard var name = socSecurityFloorNVName() else { return nil }
      return withUnsafeBytes(of: &name) { name in
        readTPMSecurityFloor(&tpm.pointee, index: socSecurityFloorNVIndex, name: name)
      }
    case .element(let element): return readSecureElementSecurityFloor(&element.pointee)
    }
  }

  /// Section 6.4 rule 1.
  func measure(
    state: inout MeasurementLog, log: UnsafeMutableRawBufferPointer,
    bootSet: UnsafeRawBufferPointer, configuration: UnsafeRawBufferPointer, developerMode: Bool
  ) -> Bool {
    switch self {
    case .tpm(let tpm):
      measureSoCBootSet(
        &tpm.pointee, state: &state, log: log, bootSet: bootSet, configuration: configuration,
        developerMode: developerMode)
    case .element(let element):
      measureSoCBootSet(
        secureElement: &element.pointee, state: &state, log: log, bootSet: bootSet,
        configuration: configuration, developerMode: developerMode)
    }
  }

  /// Section 6.5 rule 3: the floor rises after a confirmed boot.
  func advanceFloor(
    for admission: ProtectedBootSetAdmission, store: inout PayloadSlotStore
  ) -> Bool {
    let advance: ConfirmedBootFloorAdvance
    switch self {
    case .tpm(let tpm):
      guard var name = socSecurityFloorNVName() else { return false }
      let none = UnsafeRawBufferPointer(start: UnsafeRawPointer(tpm), count: 0)
      advance = withUnsafeBytes(of: &name) { name in
        advanceConfirmedBootFloor(
          for: admission, store: &store, port: &tpm.pointee, index: socSecurityFloorNVIndex,
          name: name, platformAuthorization: none, incrementBudget: 4096)
      }
    case .element(let element):
      advance = advanceConfirmedBootFloor(
        for: admission, store: &store, secureElement: &element.pointee)
    }
    return confirmedBootFloorAdvancePermitsBoot(advance)
  }

  /// What must be closed before the kernel runs. On a TPM nothing after
  /// tarboot may advance the counter or redefine the indices; a secure
  /// element's counters only ever rise and its slots are its own.
  func close() -> Bool {
    switch self {
    case .tpm(let tpm): lockSoCPlatformHierarchy(&tpm.pointee)
    case .element: true
    }
  }
}
