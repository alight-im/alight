import LibTesseraNative
import LibTesseraTarwin
import TarwinABI
import TarwinKernelCalls
import TarwinObject
import TarwinSyscall
import Testing

// Section 31 row "Grants and presence" against the kernel's own boundary
// (`PresenceCalls`): the kernel proves the Presence handle, the completion
// port, a brokered process and every user span, then hands the request to
// the Presence service. The service here is the test's: it keeps what the
// kernel forwarded, read out of the caller's memory the way the boundary
// copies it at entry.

/// What the Presence service received for one request.
struct PresenceRequest {
  var number: UInt64
  var words: [UInt64]
  /// The spans the call names, copied while the call is in the kernel.
  var token: [UInt8] = []
  var options: [UInt8] = []
  var name: [UInt8] = []
  var parameters: [UInt8] = []
  var suggestedName: [UInt8] = []

  func word(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
    bytes.withUnsafeBytes {
      UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
    }
  }
  var tokenWords: [UInt64] { (0..<4).map { word(token, $0 * 8) } }
}

final class PresenceService {
  var handles: [UInt64: (kind: UInt32, rights: UInt64)] = [:]
  var ports: Set<UInt64> = []
  /// Process handles the caller manages inside its own job tree.
  var managed: Set<UInt64> = []
  var requests: [PresenceRequest] = []
  var answer = PresenceOutcome.submitted
}

struct PresenceBoundary: PresenceContext {
  let service: PresenceService

  mutating func preflight(handle: UInt64, kind: UInt32, need: UInt64, port: UInt64)
    -> PresenceOutcome?
  {
    if handle != 0 || kind != 0 {
      guard let held = service.handles[handle] else { return .invalidHandle }
      guard held.kind == kind else { return .wrongType }
      guard held.rights & need == need else { return .accessDenied }
    }
    return service.ports.contains(port) ? nil : .invalidHandle
  }

  mutating func brokered(process: UInt64) -> PresenceOutcome? {
    guard let held = service.handles[process] else { return .invalidHandle }
    guard held.kind == TarwinKind.process else { return .wrongType }
    return service.managed.contains(process) ? nil : .accessDenied
  }

  mutating func spanInRange(_ address: UInt64, _ count: UInt64) -> Bool {
    let (end, overflow) = address.addingReportingOverflow(count)
    return !overflow && address >= 4096 && end <= wholeUserRange.upperBound
  }

  mutating func forward(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> PresenceOutcome {
    guard service.answer == .submitted else { return service.answer }
    var request = PresenceRequest(number: number, words: Array(words))
    let tokenBytes = Int(PresenceCalls<Self>.tokenBytes)
    switch number {
    case TarwinCall.grantRequest:
      request.token = load(words[5], tokenBytes)
    case TarwinCall.pickerPresent:
      request.options = load(words[2], Int(PresenceCalls<Self>.pickerOptionBytes))
      request.token = load(words[3], tokenBytes)
      let length = request.word(request.options, 40)
      if length != 0 {
        request.suggestedName = load(request.word(request.options, 32), Int(length))
      }
    case TarwinCall.authorizationRequest:
      request.name = load(words[1], Int(words[2]))
      if words[4] != 0 { request.parameters = load(words[3], Int(words[4])) }
      request.token = load(words[6], tokenBytes)
    case TarwinCall.settingsRedirect:
      request.name = load(words[1], Int(words[2]))
      request.token = load(words[3], tokenBytes)
    default:
      break
    }
    service.requests.append(request)
    return .submitted
  }
}

/// The trap in front of the Presence boundary; arguments past the register
/// set are copied from the caller's argument block by the kernel's copy.
struct PresenceGate: NativeGate {
  let isa: CallISA
  let service: PresenceService

  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    var provider = UserCopyProvider(
      domain: PresenceCalls(context: PresenceBoundary(service: service)),
      primitive: ObjectKernel.Copy(), userRange: wholeUserRange)
    var scratch = [UInt64](repeating: 0, count: 16)
    let outcome = scratch.withUnsafeMutableBufferPointer { scratch in
      dispatchCall(
        isa: isa, savedPC: 0x1010, libraryCode: 0x1000..<0x2000, userRange: wholeUserRange,
        number: number, registers: registers, scratch: scratch, provider: &provider)
    }
    guard case .returned(let result) = outcome else { return CallResult(status: 90 | 1 << 32) }
    return result
  }
}

private let presence = Handle(raw: 0x41)
private let node = Handle(raw: 0x42)
private let port = Handle(raw: 0x9)
private let child = Handle(raw: 0x50)
private let token = InteractionToken(id: GrantId(low: 0xAA, high: 0xBB), surfaceId: 4, issued: 900)

private func onEveryPresence(
  _ body: (inout LibTessera<PresenceGate>, PresenceService) throws -> Void
) rethrows {
  for isa in [CallISA.aarch64, .x64, .rv64] {
    let service = PresenceService()
    service.handles[presence.raw] = (TarwinKind.presence, TarwinRights.grant | TarwinRights.inspect)
    service.handles[node.raw] = (TarwinKind.node, TarwinRights.read)
    service.handles[child.raw] = (TarwinKind.process, TarwinRights.manage)
    service.ports = [port.raw]
    service.managed = [child.raw]
    var tessera = LibTessera(gate: PresenceGate(isa: isa, service: service))
    try body(&tessera, service)
  }
}

@Test func aGrantRequestReachesPresenceWithItsTargetAndToken() throws {
  try onEveryPresence { tessera, service in
    try tessera.grantRequest(
      presence: presence, target: node, rights: [.read, .write], lifetime: .persistent,
      forProcess: child, token: token, port: port, key: 300)
    let request = try #require(service.requests.last)
    #expect(request.number == TarwinCall.grantRequest)
    #expect(request.words[0] == presence.raw && request.words[1] == node.raw)
    #expect(Rights(rawValue: request.words[2]) == [.read, .write])
    #expect(request.words[3] == UInt64(GrantLifetime.persistent.rawValue))
    #expect(request.words[4] == child.raw)
    #expect(request.words[6] == port.raw && request.words[7] == 300)
    // The token is copied at entry, while the caller's record lives.
    #expect(request.tokenWords == [0xAA, 0xBB, 4, 900])

    // What only the kernel can check is refused before the service hears.
    let before = service.requests.count
    func ask(presence: Handle = presence, target: Handle = node, process: Handle = .invalid,
      port: Handle = port) -> ErrorCode?
    {
      refusal {
        try tessera.grantRequest(
          presence: presence, target: target, rights: [.read], lifetime: .session,
          forProcess: process, token: token, port: port, key: 1)
      }
    }
    #expect(ask(presence: Handle(raw: 0x77)) == .invalidHandle)
    #expect(ask(presence: node) == .wrongType)
    #expect(ask(target: presence) == .wrongType)
    #expect(ask(port: Handle(raw: 0x78)) == .invalidHandle)
    #expect(ask(process: node) == .wrongType)
    service.managed = []
    #expect(ask(process: child) == .accessDenied)
    service.handles[presence.raw]?.rights = TarwinRights.inspect
    #expect(ask() == .accessDenied)
    // Asking for no rights, or for "the same rights" of nothing, never enters.
    #expect(
      refusal {
        try tessera.grantRequest(
          presence: presence, target: node, rights: [], lifetime: .session, token: token,
          port: port, key: 2)
      } == .invalidArgument)
    #expect(
      refusal {
        try tessera.grantRequest(
          presence: presence, target: node, rights: Rights(rawValue: UInt64(1) << 32),
          lifetime: .session, token: token, port: port, key: 3)
      } == .invalidArgument)
    #expect(service.requests.count == before)
  }
}

@Test func aPickerCarriesItsOptionsToPresence() throws {
  try onEveryPresence { tessera, service in
    let suggested = Array("notes.txt".utf8)
    try suggested.withUnsafeBytes { name in
      var options = PickerOptions(rights: [.read, .write], lifetime: .session)
      options.flags = [.allowSubtree, .showHidden]
      options.forProcess = child
      options.startLocation = node
      options.suggestedName = Buffer(name)
      try tessera.pickerPresent(
        presence: presence, mode: .saveFile, options: options, token: token, port: port, key: 41)
    }
    let request = try #require(service.requests.last)
    #expect(request.number == TarwinCall.pickerPresent)
    #expect(request.words[0] == presence.raw)
    // Wire contract section 14.2: SaveFile follows OpenDirectories as mode 4.
    #expect(request.words[1] == 4)
    #expect(request.words[4] == port.raw && request.words[5] == 41)
    #expect(Rights(rawValue: request.word(request.options, 0)) == [.read, .write])
    #expect(UInt32(truncatingIfNeeded: request.word(request.options, 8)) == GrantLifetime.session.rawValue)
    // Wire contract section 14.2: ALLOW_SUBTREE and SHOW_HIDDEN are bits 0 and 1.
    #expect(UInt32(truncatingIfNeeded: request.word(request.options, 12)) == 3)
    #expect(request.word(request.options, 16) == child.raw)
    #expect(request.word(request.options, 24) == node.raw)
    #expect(request.suggestedName == suggested)
    #expect(request.tokenWords == [0xAA, 0xBB, 4, 900])

    service.handles[presence.raw]?.rights = TarwinRights.inspect
    #expect(
      refusal {
        try tessera.pickerPresent(
          presence: presence, mode: .openFile,
          options: PickerOptions(rights: [.read], lifetime: .once), token: token, port: port,
          key: 42)
      } == .accessDenied)
    #expect(service.requests.count == 1)
  }
}


@Test func pickerModesAndReservedFlagsAreExactAtTheBoundary() throws {
  try onEveryPresence { tessera, service in
    let options = PickerOptions(rights: [.read], lifetime: .session)
    try tessera.pickerPresent(
      presence: presence, mode: .openDirectories, options: options, token: token, port: port,
      key: 42)
    let request = try #require(service.requests.last)
    // Wire contract section 14.2: OpenDirectories is the multi-selection mode 3.
    #expect(request.words[1] == 3)

    var reserved = PickerOptions(rights: [.read], lifetime: .session)
    reserved.flags = PickerFlags(rawValue: 1 << 2)
    let before = service.requests.count
    #expect(
      refusal {
        try tessera.pickerPresent(
          presence: presence, mode: .openFile, options: reserved, token: token, port: port,
          key: 43)
      } == .invalidArgument)
    // Reserved bits are a local wire-shape failure: the kernel is not entered
    // and the Presence service sees no request.
    #expect(service.requests.count == before)
  }
}

@Test func pickerTextAndRequestedRightsAreValidatedBeforeEntry() throws {
  try onEveryPresence { tessera, service in
    let malformed: [UInt8] = [0xED, 0xA0, 0x80]
    let slashName = Array("bad/name".utf8)
    let oversizedText = [UInt8](repeating: UInt8(ascii: "x"), count: 4097)
    let entries = service.requests.count

    try malformed.withUnsafeBytes { malformed in
      try slashName.withUnsafeBytes { slash in
        try oversizedText.withUnsafeBytes { oversized in
          let emptyRights = PickerOptions(rights: [], lifetime: .session)
          #expect(
            refusal {
              try tessera.pickerPresent(
                presence: presence, mode: .openFile, options: emptyRights, token: token,
                port: port, key: 60)
            } == .invalidArgument)

          let reservedRights = PickerOptions(
            rights: Rights(rawValue: UInt64(1) << 32), lifetime: .session)
          #expect(
            refusal {
              try tessera.pickerPresent(
                presence: presence, mode: .openFile, options: reservedRights, token: token,
                port: port, key: 61)
            } == .invalidArgument)

          var malformedTitle = PickerOptions(rights: [.read], lifetime: .session)
          malformedTitle.title = Buffer(malformed)
          #expect(
            refusal {
              try tessera.pickerPresent(
                presence: presence, mode: .openFile, options: malformedTitle, token: token,
                port: port, key: 62)
            } == .invalidArgument)

          var nullText = PickerOptions(rights: [.read], lifetime: .session)
          nullText.allowedKinds = Buffer(address: 0, length: 1)
          #expect(
            refusal {
              try tessera.pickerPresent(
                presence: presence, mode: .openFile, options: nullText, token: token,
                port: port, key: 63)
            } == .invalidArgument)

          var longTitle = PickerOptions(rights: [.read], lifetime: .session)
          longTitle.title = Buffer(oversized)
          #expect(
            refusal {
              try tessera.pickerPresent(
                presence: presence, mode: .openFile, options: longTitle, token: token,
                port: port, key: 64)
            } == .invalidArgument)

          var badSaveName = PickerOptions(rights: [.create], lifetime: .session)
          badSaveName.suggestedName = Buffer(slash)
          #expect(
            refusal {
              try tessera.pickerPresent(
                presence: presence, mode: .saveFile, options: badSaveName, token: token,
                port: port, key: 65)
            } == .invalidPath)
        }
      }
    }
    // Every malformed shape was local: no request crossed the kernel boundary.
    #expect(service.requests.count == entries)
  }
}

@Test func grantsAreNamedByTheirIdentifier() throws {
  try onEveryPresence { tessera, service in
    let grant = GrantId(low: 0x1111, high: 0x2222)
    var out = [UInt8](repeating: 0, count: 256)
    try tessera.grantRestore(presence: presence, grantId: grant, port: port, key: 301)
    try tessera.grantRelease(grantId: grant, port: port, key: 302)
    try out.withUnsafeMutableBytes { out in
      try tessera.grantInfo(grantId: grant, out: out, port: port, key: 303)
      try tessera.grantList(presence: presence, out: out, port: port, key: 304)
      let address = UInt64(UInt(bitPattern: out.baseAddress))
      #expect(service.requests.count == 4)
      #expect(service.requests[0].words == [presence.raw, 0x1111, 0x2222, port.raw, 301])
      #expect(service.requests[1].words == [0x1111, 0x2222, port.raw, 302])
      #expect(service.requests[2].words == [0x1111, 0x2222, address, 256, port.raw, 303])
      #expect(service.requests[3].words == [presence.raw, address, 256, port.raw, 304])

      // Releasing needs no Presence; listing needs Inspect, restoring Grant.
      service.handles[presence.raw]?.rights = TarwinRights.grant
      #expect(refusal { try tessera.grantList(presence: presence, out: out, port: port, key: 305) } == .accessDenied)
      service.handles[presence.raw]?.rights = TarwinRights.inspect
      #expect(refusal { try tessera.grantRestore(presence: presence, grantId: grant, port: port, key: 306) } == .accessDenied)
      service.handles[presence.raw] = nil
      try tessera.grantRelease(grantId: grant, port: port, key: 307)
      #expect(refusal { try tessera.grantRelease(grantId: grant, port: Handle(raw: 0x78), key: 308) } == .invalidHandle)
      #expect(service.requests.count == 5)
    }
    // The service's own answer comes back as the call's error.
    service.answer = .notFound
    #expect(refusal { try tessera.grantRelease(grantId: grant, port: port, key: 309) } == .notFound)
  }
}

@Test func authorizationAndSettingsNameWhatTheyAskFor() throws {
  try onEveryPresence { tessera, service in
    let capability = Array("camera".utf8)
    let parameters: [UInt8] = [1, 2, 3, 4, 5]
    try capability.withUnsafeBytes { capability in
      try parameters.withUnsafeBytes { parameters in
        try tessera.authorizationRequest(
          presence: presence, capability: capability, parameters: parameters, forProcess: child,
          token: token, port: port, key: 51)
        try tessera.settingsRedirect(
          presence: presence, setting: capability, token: token, port: port, key: 52)
        // A capability with no name never enters the kernel.
        #expect(
          refusal {
            try tessera.authorizationRequest(
              presence: presence, capability: UnsafeRawBufferPointer(rebasing: capability[0..<0]),
              parameters: parameters, token: token, port: port, key: 53)
          } == .invalidArgument)
        service.managed = []
        #expect(
          refusal {
            try tessera.authorizationRequest(
              presence: presence, capability: capability, parameters: parameters,
              forProcess: child, token: token, port: port, key: 54)
          } == .accessDenied)
      }
    }
    #expect(service.requests.count == 2)
    let authorization = service.requests[0]
    #expect(authorization.number == TarwinCall.authorizationRequest)
    #expect(authorization.name == capability && authorization.parameters == parameters)
    #expect(authorization.words[0] == presence.raw && authorization.words[5] == child.raw)
    #expect(authorization.words[7] == port.raw && authorization.words[8] == 51)
    #expect(authorization.tokenWords == [0xAA, 0xBB, 4, 900])
    let redirect = service.requests[1]
    #expect(redirect.number == TarwinCall.settingsRedirect)
    #expect(redirect.name == capability)
    #expect(redirect.words[4] == port.raw && redirect.words[5] == 52)
    #expect(redirect.tokenWords == [0xAA, 0xBB, 4, 900])
  }
}

@Test func authorizationAndSettingsRespectTheirExactTransportBounds() throws {
  try onEveryPresence { tessera, service in
    let largestName = [UInt8](repeating: UInt8(ascii: "a"), count: 4096)
    let tooLongName = [UInt8](repeating: UInt8(ascii: "a"), count: 4097)
    let largestParameters = [UInt8](repeating: 0, count: 65_536)
    let tooLongParameters = [UInt8](repeating: 0, count: 65_537)
    try largestName.withUnsafeBytes { name in
      try tooLongName.withUnsafeBytes { longName in
        try largestParameters.withUnsafeBytes { parameters in
          try tooLongParameters.withUnsafeBytes { longParameters in
            try tessera.authorizationRequest(
              presence: presence, capability: name, parameters: parameters, token: token,
              port: port, key: 70)
            try tessera.settingsRedirect(
              presence: presence, setting: name, token: token, port: port, key: 71)
            let entries = service.requests.count
            #expect(entries == 2)
            #expect(
              refusal {
                try tessera.authorizationRequest(
                  presence: presence, capability: longName, parameters: parameters,
                  token: token, port: port, key: 72)
              } == .invalidArgument)
            #expect(
              refusal {
                try tessera.authorizationRequest(
                  presence: presence, capability: name, parameters: longParameters,
                  token: token, port: port, key: 73)
              } == .invalidArgument)
            #expect(
              refusal {
                try tessera.settingsRedirect(
                  presence: presence, setting: longName, token: token, port: port, key: 74)
              } == .invalidArgument)
            #expect(service.requests.count == entries)
          }
        }
      }
    }
  }
}
