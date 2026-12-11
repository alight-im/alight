/// Public synchronous-fault numbering shared by `TarwinException/offer` and
/// the packed reason of `TarwinCrash/report`. This is deliberately separate
/// from `ExceptionMessageWire`'s kernel diagnostic numbering: the public
/// debugger/crash contracts number control-flow integrity causes immediately
/// after TIR traps, with memory termination able to follow as crash-only
/// cause fifteen.
public enum SynchronousFaultReportWire {
  /// The public cause number of one synchronous fault kind.
  public static func number(of kind: SynchronousFaultKind) -> UInt32 {
    switch kind {
    case .unmappedPage: 1
    case .permission: 2
    case .alignment: 3
    case .undefinedInstruction: 4
    case .breakpoint: 5
    case .tirTrap: 6
    case .forwardEdgeIntegrity: 7
    case .returnAddressIntegrity: 8
    case .stackProtector: 9
    case .stackOverflowGuard: 10
    case .tagCheck: 11
    case .pointerAuthentication: 12
    case .controlFlow: 13
    case .shadowStack: 14
    }
  }

  /// Whether `kind` has its one canonical public spelling. The only
  /// constructible non-canonical kind is a TIR trap whose diagnostic is zero.
  public static func isCanonical(_ kind: SynchronousFaultKind) -> Bool {
    switch kind {
    case .tirTrap(let code): code != 0
    default: true
    }
  }

  /// The exact runtime-code field of a canonical kind. Zero is a real field
  /// value for faults that have no TIR diagnostic.
  public static func runtimeCode(of kind: SynchronousFaultKind) -> UInt32 {
    kind.runtimeCode ?? 0
  }

  /// Decode the one canonical cause/runtime combination. Unknown numbers,
  /// zero TIR trap diagnostics and nonzero diagnostics on causes that do not
  /// carry them are malformed rather than repaired.
  public static func decode(number: UInt32, runtimeCode runtime: UInt32) -> SynchronousFaultKind? {
    guard runtime <= UInt32(UInt16.max) else { return nil }
    switch number {
    case 1: return runtime == 0 ? .unmappedPage : nil
    case 2: return runtime == 0 ? .permission : nil
    case 3: return runtime == 0 ? .alignment : nil
    case 4: return runtime == 0 ? .undefinedInstruction : nil
    case 5: return runtime == 0 ? .breakpoint : nil
    case 6:
      return runtime != 0 ? .tirTrap(code: UInt16(truncatingIfNeeded: runtime)) : nil
    case 7: return runtime == TIRRuntimeFault.forwardEdgeIntegrity ? .forwardEdgeIntegrity : nil
    case 8: return runtime == TIRRuntimeFault.returnAddressIntegrity ? .returnAddressIntegrity : nil
    case 9: return runtime == TIRRuntimeFault.stackProtector ? .stackProtector : nil
    case 10: return runtime == TIRRuntimeFault.stackOverflowGuard ? .stackOverflowGuard : nil
    case 11: return runtime == TIRRuntimeFault.tagCheck ? .tagCheck : nil
    case 12: return runtime == 0 ? .pointerAuthentication : nil
    case 13: return runtime == 0 ? .controlFlow : nil
    case 14: return runtime == TIRRuntimeFault.returnAddressIntegrity ? .shadowStack : nil
    default: return nil
    }
  }
}
