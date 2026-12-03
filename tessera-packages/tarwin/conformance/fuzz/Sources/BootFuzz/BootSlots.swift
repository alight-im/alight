import FuzzCore
import TarwinBoot

extension BootFuzz {
  /// CRC-32 (reflected, polynomial 0xedb88320), by table-free long division.
  static func checksum(_ bytes: ArraySlice<UInt8>) -> UInt32 {
    var remainder: UInt32 = 0xffff_ffff
    for byte in bytes {
      remainder ^= UInt32(byte)
      for _ in 0..<8 { remainder = remainder & 1 == 1 ? remainder >> 1 ^ 0xedb8_8320 : remainder >> 1 }
    }
    return ~remainder
  }

  static func variable(_ active: UInt8, _ a: (UInt8, UInt8), _ b: (UInt8, UInt8), _ recover: UInt8) -> [UInt8] {
    var out: [UInt8] = [0x54, 0x53, 0x4c, 0x54, 1, active, a.0, a.1, b.0, b.1, recover, 0]
    let sum = checksum(out[...])
    for index in 0..<4 { out.append(UInt8(truncatingIfNeeded: sum >> (8 * UInt32(index)))) }
    return out
  }

  static func bootable(_ state: SlotState) -> Bool { state.tries <= 3 && (state.confirmed || state.tries > 0) }

  static func slots(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var evaluation = FuzzEvaluation(outcome: "slots")
    // The variable: written by the harness, then damaged, with the checksum
    // repaired on request so that the fields behind it are reached.
    let mode = bytes.u8()
    var presented: [UInt8]
    if mode & 1 == 1 {
      presented = bytes.take(Int(bytes.u8() % 24))
    } else {
      presented = variable(bytes.u8() % 4, (bytes.u8() % 6, bytes.u8() % 3), (bytes.u8() % 6, bytes.u8() % 3), bytes.u8() % 3)
      for _ in 0..<Int(mode >> 1 & 3) {
        let at = Int(bytes.u8() % 16)
        presented[at] = bytes.u8()
      }
      if mode & 8 != 0 {
        let sum = checksum(presented[..<12])
        for index in 0..<4 { presented[12 + index] = UInt8(truncatingIfNeeded: sum >> (8 * UInt32(index))) }
      }
      switch mode >> 4 & 3 {
      case 1: presented.removeLast(1 + Int(bytes.u8() % 15))
      case 2: presented += [UInt8](repeating: 0, count: 1 + Int(bytes.u8() % 8))
      default: break
      }
    }
    let intact = presented.count == 16 && Array(presented[0..<5]) == [0x54, 0x53, 0x4c, 0x54, 1]
      && little(presented, 12, 4) == UInt64(checksum(presented[..<12]))
    let fieldsValid = intact && presented[5] <= 1 && presented[6] <= 3 && presented[8] <= 3
      && presented[7] <= 1 && presented[9] <= 1 && presented[10] <= 1 && presented[11] <= 1
    let decoded = presented.withUnsafeBytes { decodeProtectedSlotConfiguration($0) }
    var configuration: ProtectedSlotConfiguration
    if let decoded {
      evaluation.outcome = "slots:accepted"
      evaluation.edge("outcome:slots:accepted")
      evaluation.require(intact, "slot-accepted-damaged")
      evaluation.require(!intact || fieldsValid, "slot-accepted-invalid-field")
      if fieldsValid {
        evaluation.require(
          decoded.active == presented[5] && decoded.a.tries == presented[6]
            && decoded.a.confirmed == (presented[7] == 1) && decoded.b.tries == presented[8]
            && decoded.b.confirmed == (presented[9] == 1)
            && decoded.recoveryRequested == (presented[10] == 1)
            && decoded.developerMode == (presented[11] == 1), "slot-fields-differ")
      }
      var again = [UInt8](repeating: 0xa5, count: 16)
      let wrote = again.withUnsafeMutableBytes { encodeProtectedSlotConfiguration(decoded, into: $0) }
      evaluation.require(wrote && again == presented, "slot-not-canonical")
      configuration = decoded
    } else {
      evaluation.outcome = "slots:refused"
      evaluation.edge("outcome:slots:refused")
      evaluation.require(!fieldsValid, "valid-slot-variable-refused")
      evaluation.edge("slots:refused:\(presented.count != 16 ? "length" : !intact ? "damaged" : "field")")
      // A refused variable is not a state; the selection below runs on
      // whatever a caller that ignored the refusal would have in hand.
      configuration = ProtectedSlotConfiguration(
        active: bytes.u8() % 4, a: SlotState(tries: bytes.u8() % 6, confirmed: bytes.u8() & 1 == 1),
        b: SlotState(tries: bytes.u8() % 6, confirmed: bytes.u8() & 1 == 1),
        recoveryRequested: bytes.u8() & 1 == 1)
      // The writer refuses what the reader would refuse, and writes nothing.
      let valid = configuration.active <= 1 && configuration.a.tries <= 3 && configuration.b.tries <= 3
      let room = 16 - Int(bytes.u8() % 4 == 3 ? 1 + bytes.u8() % 16 : 0)
      var storage = [UInt8](repeating: 0xa5, count: room + 16)
      let wrote = storage.withUnsafeMutableBytes {
        encodeProtectedSlotConfiguration(configuration, into: UnsafeMutableRawBufferPointer(rebasing: $0[..<room]))
      }
      evaluation.require(!wrote || (valid && room == 16), "slot-encoded-invalid")
      evaluation.require(
        storage[room...].allSatisfy { $0 == 0xa5 } && (wrote || storage.allSatisfy { $0 == 0xa5 }),
        "slot-encode-wrote-outside")
      if wrote {
        let back = storage[..<16].withUnsafeBytes { decodeProtectedSlotConfiguration($0) }
        evaluation.require(back == configuration, "valid-slot-variable-refused")
        evaluation.edge("slots:encoded")
      }
    }

    // Selection (section 6.5): the active slot, tries remaining, success.
    let recover = configuration.recoveryRequested
    let chosen = chooseSlot(configuration.active, a: configuration.a, b: configuration.b, recover: recover)
    let corrupt = configuration.active > 1 || configuration.a.tries > 3 || configuration.b.tries > 3
    evaluation.require(chosen.slot <= 2, "selection-outside-slots")
    if recover { evaluation.require(chosen.slot == 2, "recovery-request-ignored") }
    if corrupt { evaluation.require(chosen.slot == 2, "corrupt-slot-state-booted") }
    if chosen.slot <= 1 {
      let state = chosen.slot == 0 ? configuration.a : configuration.b
      evaluation.require(bootable(state), "abandoned-slot-booted")
      if !state.confirmed {
        // An unconfirmed boot is counted before it happens.
        evaluation.require(
          state.tries > 0 && chosen.remaining == state.tries - 1 && chosen.persist, "attempt-not-counted")
      }
      if !corrupt && !recover {
        let active = configuration.active == 0 ? configuration.a : configuration.b
        evaluation.require(!bootable(active) || chosen.slot == configuration.active, "bootable-active-slot-skipped")
      }
    }
    evaluation.edge("slots:chosen:\(chosen.slot):\(chosen.persist):\(corrupt ? "corrupt" : recover ? "recover" : "state")")
    // With nobody confirming, the two slots run out of tries.
    if !corrupt && !recover && !configuration.a.confirmed && !configuration.b.confirmed {
      var state = configuration
      var boots = 0
      while boots <= 7 {
        let next = chooseSlot(state.active, a: state.a, b: state.b, recover: false)
        if next.slot > 1 { break }
        boots += 1
        if next.persist {
          state.active = next.slot
          if next.slot == 0 { state.a.tries = next.remaining } else { state.b.tries = next.remaining }
        }
      }
      evaluation.require(
        boots <= Int(configuration.a.tries) + Int(configuration.b.tries), "unconfirmed-boots-unbounded")
      evaluation.edge("slots:boots:\(boots)")
    }

    // Rollback (section 6.5 item 3).
    let authenticated = bytes.u8() & 1 == 1
    let confirmed = bytes.u8() & 1 == 1
    let version = word(&bytes)
    let floor = word(&bytes)
    let error = bootSetError(authenticated, version: version, floor: floor)
    if error == 0 {
      evaluation.require(authenticated, "unauthenticated-boot-set-accepted")
      evaluation.require(version >= floor, "rollback-accepted")
    } else {
      evaluation.require(!(authenticated && version >= floor), "valid-boot-set-refused")
    }
    let raised = confirmedFloor(floor, version: version, authenticated: authenticated, confirmed: confirmed)
    evaluation.require(raised >= floor, "floor-lowered")
    evaluation.require(raised == floor || (authenticated && confirmed && raised == version), "floor-raised-unconfirmed")
    evaluation.require(!(authenticated && confirmed && version > floor) || raised == version, "floor-not-raised")
    evaluation.edge("slots:boot-set:\(error == 0):\(raised != floor)")

    // The release window a producing train must be in.
    var window: [(UInt8, UInt8, UInt8)] = []
    var trains: [TarwinTrainVersion] = []
    let shape = bytes.u8()
    for index in 0..<Int(shape % 4 == 3 ? 53 : shape % 4 + 1) {
      let train: (UInt8, UInt8, UInt8) =
        shape & 0x80 == 0
        ? (UInt8(22 + index / 12), UInt8(1 + index % 12), 1 + UInt8(index % 2))
        : (bytes.u8() % 101, bytes.u8() % 14, bytes.u8() % 7)
      if let version = TarwinTrainVersion(year: train.0, month: train.1, week: train.2) {
        window.append(train)
        trains.append(version)
      }
    }
    let producer: (UInt8, UInt8, UInt8)
    if shape & 0x40 == 0, !window.isEmpty {
      producer = window[Int(bytes.u8()) % window.count]
    } else {
      producer = (bytes.u8() % 101, bytes.u8() % 14, bytes.u8() % 7)
    }
    if let current = trains.last {
      var ordered = window.count <= 52
      for index in window.indices.dropFirst() where !(window[index - 1] < window[index]) { ordered = false }
      let inside = ordered && window.contains { $0 == producer }
      let accepted = trains.withUnsafeBufferPointer {
        bootTrainAccepted(
          producerYear: producer.0, producerMonth: producer.1, producerWeek: producer.2,
          current: current, history: $0)
      }
      evaluation.require(!accepted || inside, "train-outside-window-accepted")
      evaluation.require(accepted || !inside, "train-inside-window-refused")
      evaluation.edge("slots:train:\(accepted):\(ordered):\(window.count > 52)")
    }
    return evaluation
  }

  static var slotSeeds: [[UInt8]] {
    var out: [[UInt8]] = []
    // mode, active, a tries, a confirmed, b tries, b confirmed, recover,
    // then authenticated, confirmed, version, floor, window shape, producer.
    let tail: [UInt8] = [1, 1, 5, 4, 2, 0]
    for active in 0..<2 as Range<UInt8> {
      for a in 0..<4 as Range<UInt8> {
        for b in [0, 1, 3] as [UInt8] {
          for flags in 0..<4 as Range<UInt8> {
            out.append([4, 0, active, a, flags & 1, b, flags >> 1, 0] + tail)
          }
        }
      }
    }
    out.append([4, 0, 0, 3, 1, 3, 1, 1] + tail)  // recovery asked for
    out.append([4, 0, 2, 3, 1, 3, 1, 0] + tail)  // a third slot, written without complaint
    out.append([4, 0, 0, 4, 1, 3, 1, 0] + tail)  // four tries
    out.append([4, 0, 0, 3, 2, 3, 1, 0] + tail)  // a flag that is neither
    out.append([4, 0, 0, 3, 1, 3, 1, 2] + tail)
    for at in 0..<16 as Range<UInt8> {
      out.append([4, 2, 0, 3, 1, 3, 1, 0, at, 0x7f] + tail)  // damaged
      out.append([4, 2 | 8, 0, 3, 1, 3, 1, 0, at, 0x7f] + tail)  // damaged and resummed
      out.append([4, 2 | 8, 0, 3, 1, 3, 1, 0, at, 1] + tail)
    }
    out.append([4, 16, 0, 3, 1, 3, 1, 0, 0] + tail)  // one byte short
    out.append([4, 32, 0, 3, 1, 3, 1, 0, 0] + tail)  // one byte long
    out.append([4, 1, 0] + tail)  // nothing at all
    // A refused variable, then a state for the writer and a room for it.
    for room in [0, 3] as [UInt8] {
      out.append([4, 1, 0, 0, 3, 1, 2, 0, 0, room, 0] + tail)
      out.append([4, 1, 0, 2, 3, 1, 2, 0, 0, room, 0] + tail)
      out.append([4, 1, 0, 0, 5, 1, 2, 0, 1, room, 15] + tail)
    }
    for rollback in [[0, 1, 5, 4], [1, 0, 5, 4], [1, 1, 4, 5], [1, 1, 5, 5], [0, 0, 4, 5], [1, 1, 0xa5, 0]] as [[UInt8]] {
      out.append([4, 0, 0, 3, 1, 3, 1, 0] + rollback + [2, 0])
    }
    for shape in [0, 1, 2, 3, 0x40, 0x43] as [UInt8] {
      out.append([4, 0, 0, 3, 1, 3, 1, 0, 1, 1, 5, 4, shape, 0, 23, 2, 1])
    }
    out.append([4, 0, 0, 3, 1, 3, 1, 0, 1, 1, 5, 4, 0x82, 26, 11, 1, 26, 10, 1, 26, 11, 1, 0])
    out.append([4, 0, 0, 3, 1, 3, 1, 0, 1, 1, 5, 4, 0x81, 26, 11, 1, 26, 11, 1, 0])
    return out
  }
}
