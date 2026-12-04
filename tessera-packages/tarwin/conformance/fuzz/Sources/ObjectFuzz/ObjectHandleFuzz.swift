import FuzzCore
import TarwinObject

/// Malformed-input harness for the handle slot arithmetic every system call
/// relies on (Tarwin section 9.3): the 20-bit index, generation and salt in
/// a handle name, exact type and rights classification, installation under a
/// rights ceiling, revocation and rights derivation. The harness never
/// trusts bit patterns it chose itself: every operation is judged against a
/// small model written from section 9 and LibTessera's rights rules, and the
/// whole public slot state is compared after each mutation.
///
/// Input layout: one shape byte, one operation-count byte, then up to 24
/// operations of one operation byte, one flavor byte and three little-endian
/// words. The words are normalized into boundary cases, so arbitrary bytes
/// reach deep states instead of only the first rejection.
public enum ObjectHandleFuzz: FuzzTarget {
  public static let name = "object-handles"
  public static let surface = "handle-slot-validation"
  public static let maximumInputBytes = 2 + 24 * 26
  public static let failureVocabulary = [
    "object-kind-differs", "handle-index-differs",
    "name-differs", "zero-name-published",
    "install-valid-refused", "install-invalid-accepted", "install-state-differs",
    "check-differs", "revoke-result-differs", "revoke-state-differs",
    "derive-differs", "slot-state-differs",
  ]

  private struct Operation {
    var op: UInt8 = 0
    var flavor: UInt8 = 0
    var a: UInt64 = 0
    var b: UInt64 = 0
    var c: UInt64 = 0
  }

  private struct Script {
    let salt: UInt8
    let operations: [Operation]

    init(_ bytes: [UInt8]) {
      var input = FuzzBytes(bytes)
      salt = input.u8()
      let count = min(24, Int(input.u8()))
      var operations: [Operation] = []
      operations.reserveCapacity(count)
      for _ in 0..<count {
        var operation = Operation()
        operation.op = input.u8()
        operation.flavor = input.u8()
        operation.a = input.u64()
        operation.b = input.u64()
        operation.c = input.u64()
        operations.append(operation)
      }
      self.operations = operations
    }
  }

  private struct Model {
    var generation: UInt64 = 1
    var koid: UInt64 = 0
    var rights: UInt64 = 0
    var kind: UInt32 = 0
  }

  private static let validKinds: [UInt32] = [
    TarwinKind.port, TarwinKind.channel, TarwinKind.memory, TarwinKind.process,
    TarwinKind.node, TarwinKind.wakeLock, TarwinKind.presence, TarwinKind.interrupt,
    TarwinKind.virtualMachine, TarwinKind.probe, TarwinKind.resource, TarwinKind.fence,
  ]

  public static func seeds() -> [[UInt8]] {
    func operation(_ op: UInt8, _ flavor: UInt8, _ a: UInt64 = 0, _ b: UInt64 = 0, _ c: UInt64 = 0) -> [UInt8] {
      var writer = FuzzWriter()
      writer.u8(op)
      writer.u8(flavor)
      writer.u64(a)
      writer.u64(b)
      writer.u64(c)
      return writer.bytes
    }
    func script(_ operations: [[UInt8]], salt: UInt8 = 0x5a) -> [UInt8] {
      var writer = FuzzWriter()
      writer.u8(salt)
      writer.u8(UInt8(operations.count))
      for operation in operations { writer.append(operation) }
      return writer.bytes
    }

    return [
      [],
      script([
        operation(2, 0, 40, 0, 0),  // valid install: valid kind, valid ceiling, grant = ceiling
        operation(3, 0),
        operation(4, 0),
        operation(5, 0),
        operation(3, 0),
      ]),
      script([
        operation(2, 1),  // zero koid
        operation(2, 4),  // kind zero
        operation(2, 8),  // reserved kind 17/18
        operation(2, 16, 9, 0, 5),  // presence without transfer/duplicate is valid
        operation(3, 3),
        operation(4, 3),
      ]),
      script([
        operation(2, 0, 76, 0, 0),
        operation(4, 1, 0, 0, 1), operation(4, 2, 0, 0, 2),
        operation(4, 3, 0, 0, 3), operation(4, 4, 0, 0, 4),
        operation(4, 5, 0xffff_ffff_ffff_ffff, 0, 5),
        operation(4, 64, 0, 0, 0), operation(4, 0, 4, 0, 0),
      ]),
      script([
        operation(6, 0, TarwinRights.duplicate | TarwinRights.read, TarwinRights.read, 1),
        operation(6, 1, TarwinRights.read, TarwinRights.read, 1),
        operation(6, 2, TarwinRights.duplicate, TarwinRights.same, 1),
        operation(6, 3, TarwinRights.duplicate, TarwinRights.same, 0),
        operation(6, 4, 0xffff_ffff, 0x1_0000_0000, 0),
      ], salt: 0xff),
      script([
        operation(0, 0, 0), operation(0, 1, 1), operation(0, 2, 16),
        operation(0, 3, 17), operation(0, 4, 18), operation(0, 5, 19),
        operation(0, 6, 32), operation(0, 7, 33),
        operation(1, 0, 0), operation(1, 1, 0xfffff), operation(1, 2, 0x100000),
        operation(1, 3, 0xffff_ffff_ffff_ffff),
      ]),
    ]
  }

  public static func evaluate(_ bytes: [UInt8]) -> FuzzEvaluation {
    run(Script(bytes))
  }

  private static func run(_ script: Script) -> FuzzEvaluation {
    var result = FuzzEvaluation(outcome: "completed")
    var slot = unusedHandleSlot()
    var model = Model()

    func modelKindAllocated(_ kind: UInt32) -> Bool {
      (kind >= 1 && kind <= 16) || (kind >= 19 && kind <= 32)
    }

    func modelName(salt: UInt8, index: UInt32) -> UInt64 {
      if index >= 1_048_576 || model.koid == 0 { return 0 }
      if model.generation == 0 || model.generation > 0xf_ffff_ffff { return 0 }
      return (UInt64(salt) << 56) | (model.generation << 20) | UInt64(index)
    }

    func compareSlot(_ failure: String) {
      result.require(slot.generation == model.generation, failure)
      result.require(slot.koid == model.koid, failure)
      result.require(slot.rights == model.rights, failure)
      result.require(slot.kind == model.kind, failure)
    }

    func salt(_ flavor: UInt8, _ word: UInt64) -> UInt8 {
      switch flavor & 3 {
      case 0: return script.salt
      case 1: return 0
      case 2: return 0xff
      default: return UInt8(truncatingIfNeeded: word)
      }
    }

    func index(_ flavor: UInt8, _ word: UInt64) -> UInt32 {
      switch (flavor >> 2) & 7 {
      case 0: return 0
      case 1: return 1
      case 2: return 0xfffff
      case 3: return 0x100000
      case 4: return 0x100001
      case 5: return 0xffff_ffff
      case 6: return UInt32(truncatingIfNeeded: word)
      default: return UInt32(truncatingIfNeeded: word & HandleLayout.indexMask)
      }
    }

    for operation in script.operations {
      switch operation.op % 7 {
      case 0:
        let kind = UInt32(truncatingIfNeeded: operation.a)
        let expected = modelKindAllocated(kind)
        result.require(objectKindAllocated(kind) == expected, "object-kind-differs")
        result.edge(expected ? "kind:allocated" : "kind:unallocated")
        if kind == 17 || kind == 18 { result.edge("kind:reserved") }
        if kind == 0 { result.edge("kind:none") }
        if kind > 32 { result.edge("kind:high") }

      case 1:
        let expected = UInt32(truncatingIfNeeded: operation.a & 0xfffff)
        result.require(handleIndex(operation.a) == expected, "handle-index-differs")
        result.edge(operation.a > 0xfffff ? "index:masked" : "index:exact")

      case 2:
        let koid: UInt64
        switch operation.flavor & 3 {
        case 0: koid = 1 + operation.a % 1_000_000
        case 1: koid = 0
        case 2: koid = UInt64.max
        default: koid = operation.a
        }
        let kind: UInt32
        switch (operation.flavor >> 2) & 7 {
        case 0: kind = validKinds[Int(operation.a % UInt64(validKinds.count))]
        case 1: kind = 0
        case 2: kind = operation.a & 1 == 0 ? 17 : 18
        case 3: kind = 33 + UInt32(truncatingIfNeeded: operation.a % 16)
        case 4: kind = TarwinKind.presence
        default: kind = UInt32(truncatingIfNeeded: operation.a)
        }
        let ceiling: UInt64
        switch (operation.flavor >> 5) & 3 {
        case 0: ceiling = 0xffff_ffff
        case 1: ceiling = 0xffff
        case 2: ceiling = operation.b
        default: ceiling = 0
        }
        let grant: UInt64
        switch operation.c % 8 {
        case 0: grant = ceiling
        case 1: grant = ceiling & 0xffff_ffff
        case 2: grant = ceiling &+ 1
        case 3: grant = ceiling | 0x1_0000_0000
        case 4: grant = TarwinRights.duplicate | TarwinRights.transfer
        case 5: grant = 0
        case 6: grant = operation.c
        default: grant = ceiling & 0xffff
        }

        let valid = model.koid == 0 && model.generation != 0
          && model.generation <= 0xf_ffff_ffff
          && koid != 0 && modelKindAllocated(kind)
          && (grant & ceiling) == grant && grant >> 32 == 0
          && !(kind == TarwinKind.presence
            && (grant & (TarwinRights.duplicate | TarwinRights.transfer)) != 0)
        let accepted = slot.install(koid, kind, grant, ceiling)
        result.require(!(valid && !accepted), "install-valid-refused")
        result.require(!(!valid && accepted), "install-invalid-accepted")
        if valid {
          model.koid = koid
          model.kind = kind
          model.rights = grant
        }
        compareSlot("install-state-differs")
        result.edge(accepted ? "install:accepted" : "install:refused")
        if accepted && kind == TarwinKind.presence { result.edge("install:presence") }
        if !valid && koid == 0 { result.edge("install:zero-koid") }
        if !valid && !modelKindAllocated(kind) { result.edge("install:bad-kind") }
        if !valid && (grant & ceiling) != grant { result.edge("install:rights-expand") }
        if !valid && grant >> 32 != 0 { result.edge("install:high-rights") }

      case 3:
        let salt = salt(operation.flavor, operation.a)
        let index = index(operation.flavor, operation.b)
        let expected = modelName(salt: salt, index: index)
        let actual = slot.name(salt, index)
        result.require(actual == expected, "name-differs")
        if expected == 0 { result.require(actual == 0, "zero-name-published") }
        result.edge(expected == 0 ? "name:invalid" : "name:valid")
        if index >= 1_048_576 { result.edge("name:index-outside-table") }
        if salt != script.salt { result.edge("name:other-salt") }

      case 4:
        let salt = salt(operation.flavor, operation.a)
        let index = index(operation.flavor, operation.b)
        let correct = modelName(salt: salt, index: index)
        let value: UInt64
        switch operation.c % 8 {
        case 0: value = correct
        case 1: value = 0
        case 2: value = correct ^ (UInt64(1) << UInt64(20 + operation.a % 36))
        case 3: value = correct ^ 1
        case 4: value = correct ^ (UInt64(1) << 56)
        case 5: value = operation.a
        case 6: value = correct == 0 ? 0 : correct - (UInt64(1) << 20)
        default: value = correct | (UInt64(1) << 19)
        }
        let expectedKind: UInt32
        switch operation.flavor >> 5 {
        case 0: expectedKind = model.kind
        case 1: expectedKind = 0
        case 2: expectedKind = model.kind == TarwinKind.port ? TarwinKind.channel : TarwinKind.port
        default: expectedKind = UInt32(truncatingIfNeeded: operation.b)
        }
        let need: UInt64
        switch operation.a % 6 {
        case 0: need = 0
        case 1: need = model.rights
        case 2:
          need = model.rights == 0 ? 1 : (model.rights & (~model.rights + 1))
        case 3: need = (model.rights & 1) == 0 ? 1 : 2
        case 4: need = 0x1_0000_0000
        default: need = operation.c
        }

        let name = modelName(salt: salt, index: index)
        let expected: HandleCheck
        if value == 0 || value != name {
          expected = .invalidHandle
        } else if expectedKind != 0 && expectedKind != model.kind {
          expected = .wrongType
        } else if (model.rights & need) != need {
          expected = .accessDenied
        } else {
          expected = .allowed
        }
        let actual = slot.check(value, salt, index, expectedKind, need)
        result.require(sameCheck(actual, expected), "check-differs")
        switch expected {
        case .allowed: result.edge("check:allowed")
        case .invalidHandle: result.edge("check:invalid")
        case .wrongType: result.edge("check:wrong-type")
        case .accessDenied: result.edge("check:access-denied")
        }

      case 5:
        let expected = model.koid
        let actual = slot.revoke()
        result.require(actual == expected, "revoke-result-differs")
        if model.koid != 0 {
          model.koid = 0
          model.kind = 0
          model.rights = 0
          if model.generation == 0xf_ffff_ffff {
            model.generation = 0
          } else {
            model.generation += 1
          }
        }
        compareSlot("revoke-state-differs")
        result.edge(expected == 0 ? "revoke:empty" : "revoke:live")

      default:
        let duplicate = operation.c & 1 != 0
        let source: UInt64
        switch operation.flavor & 3 {
        case 0: source = operation.a
        case 1: source = 0xffff
        case 2: source = TarwinRights.duplicate | TarwinRights.read
        default: source = 0
        }
        let requested: UInt64
        switch (operation.flavor >> 2) & 3 {
        case 0: requested = operation.b
        case 1: requested = source
        case 2: requested = TarwinRights.same
        default: requested = source &+ 1
        }
        let expected: Bool
        if duplicate && (source & TarwinRights.duplicate) == 0 {
          expected = false
        } else if requested == TarwinRights.same {
          expected = duplicate
        } else {
          expected = (source & requested) == requested
        }
        result.require(handleMayDerive(source, requested, duplicate) == expected, "derive-differs")
        result.edge(expected ? "derive:allowed" : "derive:refused")
        if requested == TarwinRights.same { result.edge("derive:same-sentinel") }
        if duplicate { result.edge("derive:duplicate") }
      }
      compareSlot("slot-state-differs")
    }
    return result
  }

  private static func sameCheck(_ left: HandleCheck, _ right: HandleCheck) -> Bool {
    switch (left, right) {
    case (.allowed, .allowed), (.invalidHandle, .invalidHandle),
      (.wrongType, .wrongType), (.accessDenied, .accessDenied):
      return true
    default:
      return false
    }
  }
}
