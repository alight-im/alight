import Foundation

/// The benchmark inputs: five kinds of data at four sizes, from 4 KiB to 16 MiB.
enum BenchmarkCorpus {
    enum Kind: String, CaseIterable {
        /// Manual pages (troff source): real English prose with markup.
        case text
        /// Little-endian records of counters, small integers and floats.
        case binary
        /// Mach-O executables from /usr/bin, /usr/sbin and /usr/libexec.
        case executable
        /// Uniformly random bytes.
        case random
        /// A short phrase repeated with rare single-byte changes.
        case repetitive
    }

    static let sizes = [4 << 10, 64 << 10, 1 << 20, 16 << 20]

    static func label(size: Int) -> String {
        size >= 1 << 20 ? "\(size >> 20)M" : "\(size >> 10)K"
    }

    /// Parses "4K", "64K", "1M", "16M".
    static func size(label: String) -> Int? {
        let unit = label.last.map(String.init)?.uppercased()
        guard let count = Int(label.dropLast()) else { return nil }
        switch unit {
        case "K": return count << 10
        case "M": return count << 20
        default: return nil
        }
    }

    struct Input {
        let kind: Kind
        let bytes: [UInt8]
        var name: String { "\(kind.rawValue)-\(BenchmarkCorpus.label(size: bytes.count))" }
    }

    private static func generator(seed: UInt64) -> () -> UInt64 {
        var state = seed
        return {
            state &+= 0x9e37_79b9_7f4a_7c15
            var mixed = state
            mixed = (mixed ^ (mixed >> 30)) &* 0xbf58_476d_1ce4_e5b9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94d0_49bb_1331_11eb
            return mixed ^ (mixed >> 31)
        }
    }

    /// Concatenates the files that pass `accept`, in name order, until `count` bytes.
    private static func concatenated(directories: [String], count: Int, accept: ([UInt8]) -> Bool) -> [UInt8]? {
        var output = [UInt8]()
        output.reserveCapacity(count)
        let manager = FileManager.default
        for directory in directories {
            guard let enumerator = manager.enumerator(atPath: directory) else { continue }
            let names = (enumerator.allObjects as? [String] ?? []).sorted()
            for name in names {
                let path = directory + "/" + name
                var isDirectory: ObjCBool = false
                guard manager.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue,
                    let data = manager.contents(atPath: path)
                else { continue }
                let bytes = [UInt8](data)
                guard accept(bytes) else { continue }
                output += bytes.prefix(count - output.count)
                if output.count == count { return output }
            }
        }
        return output.isEmpty ? nil : output
    }

    /// Repeats `bytes` to fill `count`.
    private static func filled(_ bytes: [UInt8], count: Int) -> [UInt8] {
        var output = [UInt8]()
        output.reserveCapacity(count)
        while output.count < count { output += bytes.prefix(count - output.count) }
        return output
    }

    private static func text(count: Int) -> [UInt8] {
        let pages = concatenated(directories: ["/usr/share/man/man1", "/usr/share/man/man3"], count: count) { bytes in
            bytes.count > 64 && bytes.prefix(2) != [0x1f, 0x8b] && bytes.prefix(512).allSatisfy { $0 == 0x0a || $0 == 0x09 || ($0 >= 0x20 && $0 < 0x7f) }
        }
        return filled(pages ?? Array("The quick brown fox jumps over the lazy dog. ".utf8), count: count)
    }

    private static func executable(count: Int) -> [UInt8] {
        let machOMagics: Set<[UInt8]> = [[0xcf, 0xfa, 0xed, 0xfe], [0xca, 0xfe, 0xba, 0xbe]]
        let binaries = concatenated(directories: ["/usr/bin", "/usr/sbin", "/usr/libexec"], count: count) { bytes in
            bytes.count > 4096 && machOMagics.contains(Array(bytes.prefix(4)))
        }
        return filled(binaries ?? binary(count: count), count: count)
    }

    private static func binary(count: Int) -> [UInt8] {
        let next = generator(seed: 0xb1a7)
        var output = [UInt8]()
        output.reserveCapacity(count + 32)
        var identifier: UInt32 = 1_000
        var timestamp: UInt64 = 1_700_000_000_000
        while output.count < count {
            let random = next()
            identifier &+= 1
            timestamp &+= random % 5_000
            let level = UInt16(random >> 16 & 0x3f)
            let value = Float(Double(random >> 32 & 0xffff) / 655.36)
            withUnsafeBytes(of: identifier.littleEndian) { output += $0 }
            withUnsafeBytes(of: timestamp.littleEndian) { output += $0 }
            withUnsafeBytes(of: level.littleEndian) { output += $0 }
            withUnsafeBytes(of: value.bitPattern.littleEndian) { output += $0 }
            output += [UInt8](repeating: 0, count: Int(random >> 48 & 3) * 2)
        }
        return Array(output.prefix(count))
    }

    private static func random(count: Int) -> [UInt8] {
        let next = generator(seed: 0x7a2d)
        var output = [UInt8](repeating: 0, count: count)
        output.withUnsafeMutableBytes { bytes in
            var index = 0
            while index + 8 <= bytes.count {
                bytes.storeBytes(of: next(), toByteOffset: index, as: UInt64.self)
                index += 8
            }
            while index < bytes.count {
                bytes[index] = UInt8(truncatingIfNeeded: next())
                index += 1
            }
        }
        return output
    }

    private static func repetitive(count: Int) -> [UInt8] {
        let next = generator(seed: 0x4e9)
        var output = filled(Array("status=ok; retry=0; payload=AAAAAAAAAAAAAAAA; ".utf8), count: count)
        for _ in 0..<(count / 4096) {
            output[Int(next() % UInt64(count))] = UInt8(truncatingIfNeeded: next())
        }
        return output
    }

    static func input(_ kind: Kind, size: Int) -> Input {
        let bytes: [UInt8]
        switch kind {
        case .text: bytes = text(count: size)
        case .binary: bytes = binary(count: size)
        case .executable: bytes = executable(count: size)
        case .random: bytes = random(count: size)
        case .repetitive: bytes = repetitive(count: size)
        }
        return Input(kind: kind, bytes: bytes)
    }
}
