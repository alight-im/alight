import FuzzCore
import TarwinBoot
import TarwinUpdate

// Surface 4: the download (section 29.1). The transport is the network: it
// delivers short, stalls, claims more than it was given room for and hands
// over bytes that are not the train's.

extension UpdateFuzz {
  final class Transport: TrainTransport {
    var artifacts: [[UInt8]]
    var script: [UInt8]
    var position = 0
    let stagingBase: UnsafeMutableRawPointer
    let stagingCount: Int
    var chunk = 0
    var held = [UInt64](repeating: 0, count: 5)
    var reads = [Int](repeating: 0, count: 5)
    var lied: TrainArtifact?
    var stalled: (artifact: TrainArtifact, offset: UInt64)?
    var failures: Set<String> = []
    /// The edition the download has to ask for first, the one it asked for
    /// last, and whether it asked in this step.
    var due: TrainEdition = .wholeImage
    var edition: TrainEdition?
    var asked = false
    /// The delta the artifacts are, and whether the source serves them for
    /// a delta from any other snapshot too. It serves them as the whole
    /// image always: a source that lies about what a train extends.
    var published: TrainEdition = .wholeImage
    var publishesAny = false
    /// The source said that the edition due is not published.
    var unpublished = false

    func ask(for edition: TrainEdition) {
      // The edition for the snapshot the slot holds, and the whole image
      // only once that one turned out not to be published (29.1).
      if edition != due, !(edition == .wholeImage && unpublished) {
        failures.insert("download-asked-other-edition")
      }
      self.edition = edition
      asked = true
    }

    init(artifacts: [[UInt8]], script: [UInt8], staging: UnsafeMutableRawBufferPointer) {
      self.artifacts = artifacts
      self.script = script
      stagingBase = staging.baseAddress!
      stagingCount = staging.count
    }

    func beginStep(chunk: Int) {
      self.chunk = chunk
      reads = [Int](repeating: 0, count: 5)
      lied = nil
      stalled = nil
      asked = false
    }

    func read(
      _ artifact: TrainArtifact, at offset: UInt64, into buffer: UnsafeMutableRawBufferPointer
    ) -> Int? {
      let index = Int(artifact.rawValue)
      reads[index] += 1
      guard let base = buffer.baseAddress, base >= stagingBase,
        base + buffer.count <= stagingBase + stagingCount, buffer.count > 0
      else {
        failures.insert("transport-buffer-outside-staging")
        return nil
      }
      if buffer.count > chunk { failures.insert("download-chunk-exceeded") }
      if offset != held[index] { failures.insert("download-offset-not-resumed") }
      if !asked { failures.insert("download-read-before-asking") }
      // An edition that is not published has a manifest that ends at once.
      let serves = edition == published || edition == .wholeImage || publishesAny
      let source = serves ? artifacts[index] : []
      let left = offset < UInt64(source.count) ? source.count - Int(offset) : 0
      var count = min(left, buffer.count)
      if position < script.count {
        let step = script[position]
        position += 1
        switch step >> 6 {
        case 0:
          count = min(count, 1 + Int(step & 63))
        case 1:
          switch step & 15 {
          case 0..<6:
            stalled = (artifact, offset)
            return nil
          case 6..<9:
            lied = artifact
            return buffer.count + 1 + Int(step >> 4 & 3)
          case 9:
            lied = artifact
            return -1 - Int(step >> 4 & 3)
          default: break
          }
        default: break
        }
      }
      if !serves, artifact == .manifest, offset == 0 { unpublished = true }
      for at in 0..<count { buffer[at] = source[Int(offset) + at] }
      held[index] = offset + UInt64(count)
      return count
    }

    func forget(_ refusal: TrainDownloadRefusal) {
      switch refusal {
      case .truncated(let artifact), .corrupt(let artifact), .transportFault(let artifact):
        // A refused artifact is fetched again; the ones before it are kept.
        if artifact == .bootSet || artifact == .bootSetSignature || artifact == .delta {
          held[Int(artifact.rawValue)] = 0
          return
        }
        fallthrough
      default:
        held = [UInt64](repeating: 0, count: 5)
        unpublished = false
      }
    }
  }

  static func downloadCase(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    let fixture = small
    let tamper = bytes.u8() % 16
    let aim = word(&bytes)
    let selectorByte = bytes.u8()
    let selector = selectorByte & 0x38
    // What the inactive slot holds: the snapshot the published delta
    // extends, another one, nothing, or another one with a source that
    // serves the published delta whatever it is asked for.
    let holds = selectorByte >> 6
    let imageInUse = selectorByte & 4 != 0
    let chunkByte = bytes.u8()
    let script = bytes.rest()

    var run = running(selector, start: 1, count: 3)
    let signed = fixture.manifest(
      flags: 1, window: window(start: 1, count: 3), slot: run.slot ^ 1)
    var manifest = signed
    var signature = UpdateFuzz.signature
    var bootSet = fixture.bootSet
    var bootSignature = fixture.bootSignature
    var delta = fixture.delta
    var room =
      512 + 8192 + bootSet.count + bootSignature.count + delta.count + Int(chunkByte >> 6) * 100
    // What the first undisturbed attempt must end with.
    var expected: TrainDownloadStep = .complete
    switch tamper {
    case 1:
      signature[Int(aim % UInt64(signature.count))] ^= 0x10
      expected = .refused(.manifestSignature)
    case 2:
      manifest[Int(aim % 512)] ^= 0x04
      expected = .refused(.manifestSignature)
    case 3:
      bootSet[Int(aim % UInt64(bootSet.count))] ^= 0x01
      expected = .refused(.corrupt(.bootSet))
    case 4:
      delta[Int(aim % UInt64(delta.count))] ^= 0x80
      expected = .refused(.corrupt(.delta))
    case 5:
      bootSet.removeLast(1 + Int(aim % UInt64(bootSet.count)))
      expected = .refused(.truncated(.bootSet))
    case 6:
      delta.removeLast(1 + Int(aim % UInt64(delta.count)))
      expected = .refused(.truncated(.delta))
    case 7:
      bootSet += [UInt8](repeating: 0x33, count: 1 + Int(aim % 64))
    case 8:
      room -= 1 + Int(chunkByte >> 6) * 100 + Int(aim % 4000)
      expected = .refused(.stagingTooSmall)
    case 9:
      run.train = train(1 + 3 + Int(aim & 1))
      expected = .refused(.trainNotNewer)
    case 10:
      signature = []
      expected = .refused(.manifestSignature)
    case 11:
      signature += [UInt8](repeating: 0x77, count: 8192)
      expected = .refused(.manifestSignature)
    case 12:
      room = Int(aim % UInt64(512 + 8192 + 1))
    case 13:
      bootSignature[Int(aim % UInt64(bootSignature.count))] ^= 0x02
      expected = .refused(.corrupt(.bootSetSignature))
    case 14:
      bootSignature.removeLast(1 + Int(aim % UInt64(bootSignature.count)))
      expected = .refused(.truncated(.bootSetSignature))
    case 15:
      // The other slot's manifest, signed like this slot's.
      manifest = fixture.manifest(flags: 1, window: window(start: 1, count: 3), slot: run.slot)
      expected = .refused(.wrongSlot)
    default: break
    }
    let authority = Authority(
      signed: tamper == 15 ? manifest : signed, signature: UpdateFuzz.signature, bootSet: fixture.bootSet,
      bootSignature: fixture.bootSignature, claims: nil, floor: 0)
    var result = FuzzEvaluation(outcome: "download:pending")
    guard var system = runningSystem(run) else { return result }
    if imageInUse { system.imageSlot = system.slot == .a ? .b : .a }
    let stranger = digest(fixture.targetRoot)
    let holding: Digest256? = holds == 0 ? digest(fixture.baseRoot) : holds == 2 ? nil : stranger
    if holds != 0 {
      // The signed manifest is read before its base is: a train refused
      // for its signature, age or slot is refused for that.
      let manifestStands = ![1, 2, 9, 10, 11, 15].contains(tamper)
      if holds == 3 {
        if manifestStands { expected = .refused(.baseNotHeld) }
      } else if imageInUse {
        // No delta from what the slot holds, and the volume a running
        // image lives on is not replaced by a whole image (29.2).
        expected = .refused(.systemImageInUse)
      } else if manifestStands {
        expected = .refused(.baseNotHeld)
      }
    }

    var storage = [UInt8](repeating: 0xee, count: room + 64)
    storage.withUnsafeMutableBytes { raw in
      let staging = UnsafeMutableRawBufferPointer(rebasing: raw[32..<(32 + room)])
      guard var download = TrainDownload(staging: staging) else {
        result = FuzzEvaluation(outcome: "download:no-staging")
        result.require(room <= 512 + 8192, "sound-download-not-completed")
        return
      }
      guard room > 512 + 8192 else {
        result = FuzzEvaluation(outcome: "download:accepted-tiny")
        result.fail("download-accepted-tiny-staging")
        return
      }
      let transport = Transport(
        artifacts: [manifest, signature, bootSet, delta, bootSignature], script: script, staging: staging)
      transport.due = holding.map { .delta(from: $0) } ?? .wholeImage
      transport.published = .delta(from: digest(fixture.baseRoot))
      transport.publishesAny = holds == 3
      var carrier = transport
      var last: TrainDownloadStep?
      var steps = 0
      // Every scripted stall or lie ends one step; two more always suffice
      // for a transport that has stopped misbehaving.
      while steps < script.count + 3 {
        steps += 1
        let scripted = transport.position < script.count
        let chunk = 64 + Int(chunkByte & 63) * 64
        transport.beginStep(chunk: chunk)
        let step = download.advance(
          transport: &carrier, authority: authority, running: system, holding: holding,
          chunk: chunk)
        last = step
        if let liar = transport.lied {
          result.require(step == .refused(.transportFault(liar)), "transport-overclaim-accepted")
          result.edge("download:lie:\(liar.rawValue)")
        } else if let stall = transport.stalled {
          result.require(
            step == .interrupted(stall.artifact, offset: stall.offset), "interruption-misreported")
          result.edge("download:stall:\(stall.artifact.rawValue)")
        } else if !scripted {
          // An undisturbed attempt ends the way the artifacts decide.
          result.require(step == expected, expected == .complete ? "sound-download-not-completed" : "download-refusal-differs")
        }
        if case .refused(let refusal) = step {
          result.edge("download:refused:\(refusal)")
          transport.forget(refusal)
          switch refusal {
          case .manifestSignature, .manifestMalformed:
            result.require(transport.reads[2] + transport.reads[3] + transport.reads[4] == 0, "unsigned-manifest-followed")
          case .stagingTooSmall, .trainNotNewer, .wrongSlot, .baseNotHeld, .systemImageInUse:
            result.require(transport.reads[2] + transport.reads[3] + transport.reads[4] == 0, "oversized-train-downloaded")
          default: break
          }
        }
        if step == .complete {
          let same =
            download.isComplete && Array(download.staged(.manifest)) == signed
            && Array(download.staged(.signature)) == UpdateFuzz.signature
            && Array(download.staged(.bootSet)) == fixture.bootSet
            && Array(download.staged(.bootSetSignature)) == fixture.bootSignature
            && Array(download.staged(.delta)) == fixture.delta
          result.require(same, "download-complete-with-wrong-bytes")
          break
        }
        result.require(
          !download.isComplete && download.staged(.manifest).count == 0
            && download.staged(.delta).count == 0, "staged-before-complete")
        if !scripted { break }
      }
      result.failures.formUnion(transport.failures)
      let failures = result.failures
      let edges = result.edges
      result = FuzzEvaluation(
        outcome: last == .complete ? "download:complete" : "download:stopped", failures: failures)
      result.edges.formUnion(edges.filter { !$0.hasPrefix("outcome:") })
      result.edge("download:tamper\(tamper):\(last == .complete)")
    }
    result.require(
      zeroOrFill(storage, 0..<32) && zeroOrFill(storage, (32 + room)..<(room + 64)),
      "download-wrote-outside-staging")
    return result
  }

  static func downloadSeeds() -> [[UInt8]] {
    var out: [[UInt8]] = []
    // tamper, aim, running, chunk, then the transport's script.
    for chunk: UInt8 in [0, 1, 7, 63, 0x47] {
      out.append([4, 0, 0, 0, chunk])
      out.append([4, 0, 0, 0, chunk, 0x05, 0x40, 0x00, 0x41, 0xff, 0x3f, 0x42])
    }
    out.append([4, 0, 0, 0, 3, 0x46, 0xff])
    out.append([4, 0, 0, 0, 63, 0xff, 0xff, 0x47])
    out.append([4, 0, 0, 0, 63, 0xff, 0xff, 0xff, 0x58])
    out.append([4, 0, 0, 0, 63, 0xff, 0x49])
    out.append([4, 0, 0, 0, 63, 0xff, 0xff, 0xff, 0x79, 0x40])
    for tamper: UInt8 in 1...15 {
      out.append([4, tamper, 9, 0, 63])
      out.append([4, tamper, 0x41, 0x30, 0, 5, 0x10, 0x40, 0x3f])
    }
    // The slot holds another snapshot, nothing, or the source serves the
    // published delta whatever it is asked for; with and without a running
    // image on the slot's volume.
    for holds: UInt8 in [0x40, 0x80, 0xc0, 0x44, 0x84, 0xc4, 0x04] {
      out.append([4, 0, 0, holds, 63])
      out.append([4, 9, 0, holds, 63])
      out.append([4, 0, 0, holds, 1, 0x05, 0x40, 0x3f])
    }
    out.append([4, 12, 0xa8, 0, 0])
    out.append([4, 8, 0, 0, 0xc3])
    return out
  }
}
