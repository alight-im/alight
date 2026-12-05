import Foundation

// Detect which Swift packages are dirty for the monorepo CI.
//
// Walks the tree for Package.swift roots, reads each manifest's local
// `.package(path:)` dependencies into a graph, maps the push's changed files
// to package roots, and closes over dependents: a package is dirty when its
// own files changed or a package it (transitively) depends on changed.
//
// Emits GitHub Actions outputs (JSON matrices) on $GITHUB_OUTPUT:
//
//   macos           [{name, path, slug, tests}]         jobs on xcode-27
//   ios             [{name, path, slug, tests}]         iOS simulator jobs
//   linux           [{name, path, slug, tests, runner, arch}]
//   binaries-macos  [{name, path, slug, product}]       release binaries
//   binaries-linux  [{name, path, slug, product, runner, arch}]
//
// `--release-info` instead emits the release matrices as `macos` and `linux`,
// the exact artifact names as `artifacts`, and the validation filters plus
// package-local dependency and vetted build-plugin input export paths as the
// line-separated multiline outputs `validations` and `release_paths`.
//
// Usage:
//   swift detect_dirty.swift --before <sha> --after <sha>   diff two commits
//   swift detect_dirty.swift --changed-files <file>         take a file list
//   swift detect_dirty.swift --release-info <package-path>  release matrix
//   swift detect_dirty.swift --release-smoke                 plan all Linux releases
//
// With no usable base (first push, deleted branch, unfetchable history) every
// covered package is dirty — the safe side of "careful".

let macos: Set<String> = ["macos"]
let macosLinux: Set<String> = ["macos", "linux"]
let all: Set<String> = ["macos", "ios", "linux"]

// Directory segments that keep a package out of the build matrices. Vendored
// trees (ThirdParty, third-party) stay graph nodes — changes under them dirty
// dependents — but never get jobs of their own. Packages under a Tests/ or
// Apps/ directory are fixtures and samples; their change dirties the package
// they live in instead.
let excludedSegments: Set<String> = [".build", "checkouts", "ThirdParty",
                                     "third-party", "xtool", ".xtool-tmp"]
let fixtureSegments: Set<String> = ["Tests", "Apps", "Fixtures"]

let linuxInfra: Set<String> = [
    "infrastructure/cairn-external",
    "infrastructure/meshscale",
]

// Packages whose executable products are worth keeping as binaries: built
// release-mode on every push that dirties them (Actions artifacts from the
// `binaries-*` jobs), and buildable by release.yml for a tagged release.
// `macos` products build on xcode-27; `linux` products in the Swift container.
// This script is published with the open-source mirror, so it names only
// packages that mirror carries; projects mirrored separately keep their own
// release metadata out of this table.
let releaseProducts: [String: [String: [String]]] = [
    "apps/kcode/CLI": ["macos": ["kcode"]],
    "infrastructure/cairn-external": [
        "linux": ["cairn", "cairnd", "cairn-bench"],
    ],
    "infrastructure/meshscale": [
        "macos": ["meshscaled", "meshscale", "meshscale-management",
                  "meshscale-signal", "meshscale-relay"],
        "linux": ["meshscaled", "meshscale", "meshscale-management",
                  "meshscale-signal", "meshscale-relay"],
    ],
    "tessera-packages/tarwin/tarwin-image": [
        "macos": [
            "tarwin-image-link", "tarwin-image-sign", "tarwin-image-bootsign",
            "tarwin-image-compose", "tarwin-image-stage", "tarwin-image-verify",
        ],
        "linux": [
            "tarwin-image-link", "tarwin-image-sign", "tarwin-image-bootsign",
            "tarwin-image-compose", "tarwin-image-stage", "tarwin-image-verify",
        ],
    ],
    "tessera-packages/tarwin/tarboot": [
        "macos": ["tarboot-set"],
        "linux": ["tarboot-set"],
    ],
    "tessera-packages/tarwin/packaging": [
        "macos": ["tarwin-package-check", "tarwin-package-pack"],
        "linux": ["tarwin-package-check", "tarwin-package-pack"],
    ],
]

// Executable products that are deliberately not release artifacts. The
// release planner requires every executable product a registered package
// declares to be either in releaseProducts or here, so adding a host tool to
// a package cannot silently omit it from the release contract; the omission
// must be an explicit classification instead. Benchmarks and other internal
// development executables belong here rather than in publication matrices.
let releaseProductExclusions: [String: [String]] = [:]

// Tagged releases are source-contained, while the day-to-day CI binary
// matrix may fetch ordinary package dependencies. MeshScale's registered
// executables therefore remain CI artifacts even though their closure still
// carries remote Swift package dependencies and cannot yet make the tagged
// release provenance promise. Keep that boundary explicit here: the smoke
// validates every Linux registration that is currently source-containable
// instead of either hiding the boundary or red-marking every unrelated
// release-input change. When MeshScale's closure is vendored or mirrored into
// the tagged export, remove it from this set so the same smoke starts
// requiring its release plan.
let releaseSmokeDeferredPackages: Set<String> = ["infrastructure/meshscale"]

// Build-tool plugins run package code while the artifact is built, so their
// input files are part of the tagged source a release must export. A plugin
// is publishable only when its exact package and target are vetted here with
// every checkout-relative input file its generated build commands read.
// TarwinUpdate's two generators read the train record beside the Tarwin
// packages and the system-call table inside tarwin-syscall; everything else
// about them is executable or Swift source already inside the dependency
// closure. Macro targets are compiler plugins and have no vetted exceptions.
let vettedBuildPluginInputs: [String: [String: [String]]] = [
    "tessera-packages/tarwin/tarwin-update": [
        "RunningTrain": ["tessera-packages/tarwin/TARWIN-CHANGES.md"],
        "CallTableDigest": [
            "tessera-packages/tarwin/tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift",
        ],
    ],
]

// The package word a release tag must start with. This cannot be derived
// from the path basename: kcode lives below apps/kcode/CLI while Tarwin's
// packaging tools are released as `packaging`, and several package names
// themselves contain hyphens. Making the association explicit keeps one
// registered package's binaries from being published under another package's
// tag merely because both names satisfy the version-tag grammar.
let releaseTagPrefixes: [String: String] = [
    "apps/kcode/CLI": "kcode",
    "infrastructure/cairn-external": "cairn",
    "infrastructure/meshscale": "meshscale",
    "tessera-packages/tarwin/tarwin-image": "tarwin-image",
    "tessera-packages/tarwin/tarboot": "tarboot",
    "tessera-packages/tarwin/packaging": "packaging",
]

// Test-suite filters release.yml runs before building a package for
// publication. A filter names either a whole test target or one suite type;
// release-info verifies that promise against the checkout before any build
// starts. Tarwin releases publish image, boot-set and train-package tooling
// whose behavioral contracts are the release artifact's contract, so
// publication does not start until those suites pass at the tagged commit.
let releaseValidationFilters: [String: [String]] = [
    "tessera-packages/tarwin/tarwin-image": [
        "TarwinImageTests", "TarwinImageLinkTests",
    ],
    // tarboot-set's contract is the archive it streams: the producer suite
    // packs complete and partial sets through memory and files, then proves
    // tarboot's own reader admits exactly those bytes. The rest of Tarboot's
    // large target exercises kernel loading rather than this host tool.
    "tessera-packages/tarwin/tarboot": ["BootSetArchiveTests"],
    // Packaging validates through its whole test target rather than a list
    // of suite types: publication, recovery-media, archive and metadata
    // behavior plus the large-object throughput benchmark are all part of
    // the release contract, and a newly added suite must become release
    // evidence without a second registration that can be forgotten.
    "tessera-packages/tarwin/packaging": ["TarwinPackagingTests"],
]

// Unsafe flags are not inherently external input, but only the flags vetted
// here are known not to inject a search path, library, linker object or other
// host-dependent input. `-enable-builtin-module` exposes the compiler's own
// builtin module to Tarwin's kernel-oriented sources; `-O` is KwiftDB's
// deterministic optimisation override in debug validation builds. Anything
// else must be vetted here before a release closure may use it.
let inputFreeUnsafeBuildFlags: Set<String> = ["-enable-builtin-module", "-O"]

let linuxRunners: [[String: String]] = [
    ["runner": "ubuntu-24.04", "arch": "x86_64"],
    ["runner": "ubuntu-24.04-arm", "arch": "aarch64"],
]

let pruneDirs: Set<String> = [".git", ".build", "checkouts", "node_modules",
                              "DerivedData", "xtool", ".xtool-tmp",
                              "xcuserdata"]

func groups(_ pattern: String, in text: String) -> [String] {
    guard let expression = try? NSRegularExpression(pattern: pattern) else {
        return []
    }
    let range = NSRange(text.startIndex..., in: text)
    return expression.matches(in: text, range: range).compactMap { match in
        let group = match.numberOfRanges > 1 ? 1 : 0
        return Range(match.range(at: group), in: text)
            .map { String(text[$0]) }
    }
}

func findPackages(root: String) -> [String] {
    var packages: [String] = []
    guard let enumerator = FileManager.default.enumerator(atPath: root) else {
        return []
    }
    while let item = enumerator.nextObject() as? String {
        let last = (item as NSString).lastPathComponent
        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: (root as NSString)
            .appendingPathComponent(item), isDirectory: &isDirectory)
        if isDirectory.boolValue {
            if pruneDirs.contains(last) || last.hasSuffix(".xcodeproj") {
                enumerator.skipDescendants()
            }
        } else if last == "Package.swift" {
            packages.append((item as NSString).deletingLastPathComponent)
        }
    }
    return packages.sorted()
}

func coveredPlatforms(_ path: String) -> Set<String>? {
    let parts = path.split(separator: "/").map(String.init)
    if parts.contains(where: { excludedSegments.contains($0) }) { return nil }
    if parts.dropFirst().contains(where: { fixtureSegments.contains($0) }) {
        return nil
    }
    switch parts[0] {
    case "kios": return macos
    case "swift-packages": return all
    case "apps": return macos
    case "infrastructure": return linuxInfra.contains(path) ? macosLinux : macos
    case "languages": return macosLinux
    case "tessera-packages":
        // Tarwin's release tooling publishes Linux host tools, so its tests
        // run there too rather than letting the release matrix be the first
        // Linux build.
        return [
            "tessera-packages/tarwin/tarwin-image",
            "tessera-packages/tarwin/packaging",
        ].contains(path) ? macosLinux : macos
    default: return nil
    }
}

func ownerPackage(_ filePath: String, _ packageDirs: [String]) -> String? {
    var best: String? = nil
    for package in packageDirs {
        if filePath == package || filePath.hasPrefix(package + "/") {
            if best == nil || package.count > best!.count { best = package }
        }
    }
    return best
}

// The covered package a changed file belongs to. Files under an uncovered
// nested package (a fixture, a vendored tree) belong to the nearest covered
// package above them; files outside every package belong to nothing.
func coveredOwner(_ filePath: String, _ packageDirs: [String],
                  _ platforms: [String: Set<String>]) -> String? {
    var candidate: String? = filePath
    while let path = candidate {
        guard let package = ownerPackage(path, packageDirs) else { return nil }
        if platforms[package] != nil { return package }
        candidate = (package as NSString).deletingLastPathComponent
        if candidate!.isEmpty { return nil }
    }
    return nil
}

func dependentsClosure(_ changed: Set<String>,
                       _ deps: [String: Set<String>]) -> Set<String> {
    var dirty = changed
    var queue = Array(changed)
    while let dep = queue.popLast() {
        for (package, packageDeps) in deps
        where packageDeps.contains(dep) && !dirty.contains(package) {
            dirty.insert(package)
            queue.append(package)
        }
    }
    return dirty
}

func resolvePath(_ package: String, _ relative: String) -> String {
    // Never reinterpret an absolute manifest path as one below the package:
    // split(separator:) drops the leading empty component of `/…`, and a
    // Windows drive or UNC path is absolute even when the release planner is
    // running on a POSIX host. Keeping the input visibly absolute makes the
    // caller's checkout/package containment check refuse it.
    let characters = Array(relative)
    let windowsDriveAbsolute = characters.count >= 3 &&
        characters[0].isLetter && characters[1] == ":" &&
        (characters[2] == "/" || characters[2] == "\\")
    if relative.hasPrefix("/") || relative.hasPrefix("\\") || windowsDriveAbsolute {
        return relative
    }
    var parts: [String] = []
    for component in (package + "/" + relative).split(separator: "/") {
        switch component {
        case ".": break
        case "..":
            if parts.isEmpty || parts.last == ".." {
                // Keep an escape above the checkout root visible as one.
                // Dropping it would reinterpret the dependency as a different
                // root-relative package and could mirror-check or export the
                // wrong tree.
                parts.append("..")
            } else {
                parts.removeLast()
            }
        default: parts.append(String(component))
        }
    }
    return parts.joined(separator: "/")
}

func slug(_ path: String) -> String {
    path.replacingOccurrences(of: "/", with: "-")
}

func changedFilesGit(before: String, after: String) throws -> [String] {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["git", "diff", "--name-only",
                         "--diff-filter=ACMRD", before, after]
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw NSError(domain: "git", code: Int(process.terminationStatus))
    }
    return String(decoding: data, as: UTF8.self)
        .split(separator: "\n").map(String.init)
}

func appendGitHubOutput(_ text: String) {
    guard let output = ProcessInfo.processInfo.environment["GITHUB_OUTPUT"]
    else { return }
    if !FileManager.default.fileExists(atPath: output),
       !FileManager.default.createFile(atPath: output, contents: nil) {
        fatalError("cannot create GitHub output file \(output)")
    }
    guard let handle = FileHandle(forWritingAtPath: output) else {
        fatalError("cannot open GitHub output file \(output)")
    }
    handle.seekToEndOfFile()
    handle.write(Data(text.utf8))
    handle.closeFile()
}

func emit(_ name: String, _ value: Any) {
    let text: String
    if let data = try? JSONSerialization.data(
        withJSONObject: value, options: [.withoutEscapingSlashes]),
       let encoded = String(data: data, encoding: .utf8) {
        text = encoded
    } else {
        text = "\(value)"
    }
    appendGitHubOutput("\(name)=\(text)\n")
    print("\(name)=\(text)")
}

// Emits one shell-readable value per line through GitHub's multiline output
// form. The validation jobs consume this without jq, which the Swift release
// container does not guarantee.
func emitLines(_ name: String, _ values: [String]) {
    let marker = "TARWIN_RELEASE_OUTPUT_END"
    for value in values where value.contains("\n") || value == marker {
        fatalError("multiline output \(name) cannot carry \(value)")
    }
    var output = "\(name)<<\(marker)\n"
    if !values.isEmpty {
        output += values.joined(separator: "\n") + "\n"
    }
    output += marker + "\n"
    appendGitHubOutput(output)
    print("\(name)=\(values.joined(separator: " "))")
}

struct ManifestCallScan {
    let blocks: [String]
    let errors: [String]
}

enum ManifestAscii {
    static let tab: UInt8 = 9
    static let lineFeed: UInt8 = 10
    static let carriageReturn: UInt8 = 13
    static let space: UInt8 = 32
    static let quote: UInt8 = 34
    static let hash: UInt8 = 35
    static let openParen: UInt8 = 40
    static let closeParen: UInt8 = 41
    static let star: UInt8 = 42
    static let comma: UInt8 = 44
    static let slash: UInt8 = 47
    static let colon: UInt8 = 58
    static let openBracket: UInt8 = 91
    static let backslash: UInt8 = 92
    static let closeBracket: UInt8 = 93
    static let openBrace: UInt8 = 123
    static let closeBrace: UInt8 = 125
}

// Lex just enough Swift to find manifest API calls without mistaking comment
// or string-literal text for source structure. This matters to the release
// boundary, not only to parser accuracy: a parenthesis inside a comment or a
// multiline string can otherwise unbalance a `.package` call so completely
// that the scan never records its remote dependency at all. Raw and ordinary
// strings are recognised together with multiline strings, nested block
// comments and string interpolation. Anything malformed is reported to the
// caller, which fails release planning closed rather than guessing where the
// call ends.
struct SwiftManifestLexer {
    let bytes: [UInt8]
    var errors: [String] = []

    var count: Int { bytes.count }

    func isWhitespace(_ byte: UInt8) -> Bool {
        byte == ManifestAscii.space || byte == ManifestAscii.tab ||
            byte == ManifestAscii.lineFeed || byte == ManifestAscii.carriageReturn
    }

    mutating func skippedCommentEnd(at index: Int) -> Int? {
        guard index + 1 < count,
              bytes[index] == ManifestAscii.slash else { return nil }
        if bytes[index + 1] == ManifestAscii.slash {
            var cursor = index + 2
            while cursor < count && bytes[cursor] != ManifestAscii.lineFeed {
                cursor += 1
            }
            return cursor
        }
        guard bytes[index + 1] == ManifestAscii.star else { return nil }
        var cursor = index + 2
        var depth = 1
        while cursor + 1 < count {
            if bytes[cursor] == ManifestAscii.slash &&
                bytes[cursor + 1] == ManifestAscii.star {
                depth += 1
                cursor += 2
            } else if bytes[cursor] == ManifestAscii.star &&
                bytes[cursor + 1] == ManifestAscii.slash {
                depth -= 1
                cursor += 2
                if depth == 0 { return cursor }
            } else {
                cursor += 1
            }
        }
        errors.append("an unterminated block comment")
        return count
    }

    mutating func skippedTriviaEnd(at index: Int, limit: Int) -> Int {
        var cursor = index
        while cursor < limit {
            if isWhitespace(bytes[cursor]) {
                cursor += 1
                continue
            }
            guard let end = skippedCommentEnd(at: cursor), end <= limit else {
                break
            }
            cursor = end
        }
        return cursor
    }

    func stringStart(at index: Int)
        -> (contentStart: Int, hashes: Int, multiline: Bool)? {
        var cursor = index
        var hashes = 0
        while cursor < count && bytes[cursor] == ManifestAscii.hash {
            hashes += 1
            cursor += 1
        }
        guard cursor < count && bytes[cursor] == ManifestAscii.quote else {
            return nil
        }
        if cursor + 2 < count &&
            bytes[cursor + 1] == ManifestAscii.quote &&
            bytes[cursor + 2] == ManifestAscii.quote {
            return (cursor + 3, hashes, true)
        }
        return (cursor + 1, hashes, false)
    }

    func closingDelimiterHasCorrectHashes(quoteIndex: Int, hashes: Int) -> Bool {
        var cursor = quoteIndex + 1
        for _ in 0..<hashes {
            guard cursor < count && bytes[cursor] == ManifestAscii.hash else {
                return false
            }
            cursor += 1
        }
        return true
    }

    // Length of the backslash-and-hash prefix that introduces an escape or
    // interpolation in this string. In a raw string a plain backslash is just
    // contents; only one followed by the delimiter's hash count is significant.
    func backslashPrefixLength(at index: Int, hashes: Int) -> Int? {
        guard index < count && bytes[index] == ManifestAscii.backslash else {
            return nil
        }
        if hashes == 0 { return 1 }
        var cursor = index + 1
        for _ in 0..<hashes {
            guard cursor < count && bytes[cursor] == ManifestAscii.hash else {
                return nil
            }
            cursor += 1
        }
        return cursor - index
    }

    mutating func balancedParenthesisEnd(openingAt index: Int) -> Int? {
        var cursor = index
        var depth = 0
        while cursor < count {
            if let end = skippedCommentEnd(at: cursor) {
                cursor = end
                continue
            }
            if stringStart(at: cursor) != nil {
                guard let end = skipString(startingAt: cursor) else { return nil }
                cursor = end
                continue
            }
            if bytes[cursor] == ManifestAscii.openParen {
                depth += 1
            } else if bytes[cursor] == ManifestAscii.closeParen {
                depth -= 1
                if depth == 0 { return cursor + 1 }
                if depth < 0 {
                    errors.append("a closing parenthesis without its opening parenthesis")
                    return nil
                }
            }
            cursor += 1
        }
        errors.append("an unterminated parenthesised expression")
        return nil
    }

    mutating func skipString(startingAt index: Int) -> Int? {
        guard let start = stringStart(at: index) else { return nil }
        var cursor = start.contentStart
        while cursor < count {
            if !start.multiline &&
                (bytes[cursor] == ManifestAscii.lineFeed ||
                 bytes[cursor] == ManifestAscii.carriageReturn) {
                errors.append("an unterminated string literal")
                return nil
            }
            if let prefix = backslashPrefixLength(at: cursor, hashes: start.hashes),
               cursor + prefix < count {
                let escaped = bytes[cursor + prefix]
                if escaped == ManifestAscii.openParen {
                    guard let end = balancedParenthesisEnd(openingAt: cursor + prefix)
                    else { return nil }
                    cursor = end
                    continue
                }
                cursor += prefix + 1
                continue
            }
            if start.multiline {
                if bytes[cursor] == ManifestAscii.quote,
                   cursor + 2 < count,
                   bytes[cursor + 1] == ManifestAscii.quote,
                   bytes[cursor + 2] == ManifestAscii.quote,
                   closingDelimiterHasCorrectHashes(
                       quoteIndex: cursor + 2, hashes: start.hashes) {
                    return cursor + 3 + start.hashes
                }
            } else if bytes[cursor] == ManifestAscii.quote,
                closingDelimiterHasCorrectHashes(
                    quoteIndex: cursor, hashes: start.hashes) {
                return cursor + 1 + start.hashes
            }
            cursor += 1
        }
        errors.append("an unterminated string literal")
        return nil
    }

    mutating func scanBlocks(named needle: String) -> [Range<Int>] {
        let needleBytes = Array(needle.utf8)
        func needleMatches(at index: Int) -> Bool {
            guard index + needleBytes.count <= count else { return false }
            var offset = 0
            while offset < needleBytes.count {
                if bytes[index + offset] != needleBytes[offset] { return false }
                offset += 1
            }
            return true
        }
        var ranges: [Range<Int>] = []
        var cursor = 0
        while cursor < count {
            if let end = skippedCommentEnd(at: cursor) {
                cursor = end
                continue
            }
            if stringStart(at: cursor) != nil {
                guard let end = skipString(startingAt: cursor) else { break }
                cursor = end
                continue
            }
            if needleMatches(at: cursor) {
                let open = skippedTriviaEnd(
                    at: cursor + needleBytes.count, limit: count)
                if open < count && bytes[open] == ManifestAscii.openParen {
                    guard let end = balancedParenthesisEnd(openingAt: open)
                    else { break }
                    ranges.append(open..<end)
                    cursor = end
                    continue
                }
            }
            cursor += 1
        }
        return ranges
    }
}

func scanCallBlocks(named needle: String, in manifest: String) -> ManifestCallScan {
    var lexer = SwiftManifestLexer(bytes: Array(manifest.utf8))
    let ranges = lexer.scanBlocks(named: needle)
    let blocks = ranges.map { range in
        String(decoding: lexer.bytes[range], as: UTF8.self)
    }
    return ManifestCallScan(blocks: blocks, errors: lexer.errors)
}

// Read the direct labelled arguments of one call block. The scan is lexical
// for the same reason the call-boundary scan is: a `path:` token inside a
// comment, an interpolation or a raw/multiline string is not an argument
// label, and treating it as one can disguise a remote dependency as a static
// local one. Only commas at the call's own nesting level separate arguments.
func callArguments(in block: String) -> [String: String]? {
    var lexer = SwiftManifestLexer(bytes: Array(block.utf8))
    let bytes = lexer.bytes
    guard bytes.count >= 2,
          bytes.first == ManifestAscii.openParen,
          bytes.last == ManifestAscii.closeParen else { return nil }

    var segments: [Range<Int>] = []
    var segmentStart = 1
    var cursor = 1
    let endLimit = bytes.count - 1
    var depth = 0
    while cursor < endLimit {
        if let end = lexer.skippedCommentEnd(at: cursor) {
            cursor = end
            continue
        }
        if lexer.stringStart(at: cursor) != nil {
            guard let end = lexer.skipString(startingAt: cursor) else { return nil }
            cursor = end
            continue
        }
        let byte = bytes[cursor]
        if byte == ManifestAscii.openParen ||
            byte == ManifestAscii.openBracket ||
            byte == ManifestAscii.openBrace {
            depth += 1
        } else if byte == ManifestAscii.closeParen ||
            byte == ManifestAscii.closeBracket ||
            byte == ManifestAscii.closeBrace {
            depth -= 1
            if depth < 0 { return nil }
        } else if byte == ManifestAscii.comma && depth == 0 {
            segments.append(segmentStart..<cursor)
            segmentStart = cursor + 1
        }
        cursor += 1
    }
    if depth != 0 { return nil }
    segments.append(segmentStart..<endLimit)

    func whitespaceTrimmedUpperBound(_ range: Range<Int>) -> Int {
        var upper = range.upperBound
        while upper > range.lowerBound && lexer.isWhitespace(bytes[upper - 1]) {
            upper -= 1
        }
        return upper
    }
    func identifierStart(_ byte: UInt8) -> Bool {
        (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) || byte == 95
    }
    func identifierContinue(_ byte: UInt8) -> Bool {
        identifierStart(byte) || (byte >= 48 && byte <= 57)
    }

    var arguments: [String: String] = [:]
    for segment in segments {
        let upper = whitespaceTrimmedUpperBound(segment)
        var lower = lexer.skippedTriviaEnd(at: segment.lowerBound, limit: upper)
        guard lower < upper, identifierStart(bytes[lower]) else { continue }
        var labelEnd = lower + 1
        while labelEnd < upper && identifierContinue(bytes[labelEnd]) {
            labelEnd += 1
        }
        let label = String(decoding: bytes[lower..<labelEnd], as: UTF8.self)
        lower = labelEnd
        while lower < upper && lexer.isWhitespace(bytes[lower]) { lower += 1 }
        guard lower < upper, bytes[lower] == ManifestAscii.colon else { continue }
        lower += 1
        while lower < upper && lexer.isWhitespace(bytes[lower]) { lower += 1 }
        guard lower < upper else { return nil }
        if arguments[label] != nil { return nil }
        arguments[label] = String(decoding: bytes[lower..<upper], as: UTF8.self)
    }
    return arguments
}

// Read one ordinary single-line string token. Escapes are not evaluated: the
// spelling remains visible so callers can reject interpolation and escaped
// input as dynamic rather than guessing a value SwiftPM would compute.
func ordinaryStringLiteralToken(in bytes: [UInt8], at index: Int)
    -> (end: Int, spelling: String)? {
    let lexer = SwiftManifestLexer(bytes: bytes)
    guard let literal = lexer.stringStart(at: index),
          !literal.multiline, literal.hashes == 0 else { return nil }
    var cursor = literal.contentStart
    var escaped = false
    while cursor < bytes.count {
        if escaped {
            escaped = false
            cursor += 1
            continue
        }
        if bytes[cursor] == ManifestAscii.backslash {
            escaped = true
            cursor += 1
            continue
        }
        if bytes[cursor] == ManifestAscii.lineFeed ||
            bytes[cursor] == ManifestAscii.carriageReturn {
            return nil
        }
        if bytes[cursor] == ManifestAscii.quote {
            return (cursor + 1,
                    String(decoding: bytes[literal.contentStart..<cursor],
                           as: UTF8.self))
        }
        cursor += 1
    }
    return nil
}

// Extract exactly one ordinary single-line string literal without evaluating
// it. Raw strings, multiline strings and concatenation are not one ordinary
// literal. Backslashes remain visible in the spelling so local-path callers can
// reject interpolation and escaped path spelling as dynamic input; remote
// inputs are already refused regardless of how their identity is spelled.
func ordinaryStringLiteralSpelling(_ expression: String) -> String? {
    var lexer = SwiftManifestLexer(bytes: Array(expression.utf8))
    let bytes = lexer.bytes
    let start = lexer.skippedTriviaEnd(at: 0, limit: bytes.count)
    guard let token = ordinaryStringLiteralToken(in: bytes, at: start) else {
        return nil
    }
    let end = lexer.skippedTriviaEnd(at: token.end, limit: bytes.count)
    guard end == bytes.count else { return nil }
    return token.spelling
}

// Extract an array literal containing only ordinary static strings. Escape
// sequences and interpolation are rejected rather than partially evaluated,
// because unsafe-flag vetting must compare the exact arguments SwiftPM will
// pass to the toolchain.
func ordinaryStringArrayLiteral(_ expression: String) -> [String]? {
    var lexer = SwiftManifestLexer(bytes: Array(expression.utf8))
    let bytes = lexer.bytes
    var cursor = lexer.skippedTriviaEnd(at: 0, limit: bytes.count)
    guard cursor < bytes.count,
          bytes[cursor] == ManifestAscii.openBracket else { return nil }
    cursor += 1
    var values: [String] = []
    while cursor < bytes.count {
        cursor = lexer.skippedTriviaEnd(at: cursor, limit: bytes.count)
        guard cursor < bytes.count else { return nil }
        if bytes[cursor] == ManifestAscii.closeBracket {
            cursor += 1
            cursor = lexer.skippedTriviaEnd(at: cursor, limit: bytes.count)
            return cursor == bytes.count ? values : nil
        }
        guard let token = ordinaryStringLiteralToken(in: bytes, at: cursor),
              !token.spelling.contains("\\") else { return nil }
        values.append(token.spelling)
        cursor = lexer.skippedTriviaEnd(at: token.end, limit: bytes.count)
        guard cursor < bytes.count else { return nil }
        if bytes[cursor] == ManifestAscii.comma {
            cursor += 1
            continue
        }
        guard bytes[cursor] == ManifestAscii.closeBracket else { return nil }
        cursor += 1
        cursor = lexer.skippedTriviaEnd(at: cursor, limit: bytes.count)
        return cursor == bytes.count ? values : nil
    }
    return nil
}

// `.unsafeFlags` has one unlabelled array parameter. Require the whole call
// payload to be that literal: a whitelisted spelling inside a comment must
// never make a computed flags array look statically vetted.
func unsafeBuildFlags(in block: String) -> [String]? {
    let bytes = Array(block.utf8)
    guard bytes.count >= 2,
          bytes.first == ManifestAscii.openParen,
          bytes.last == ManifestAscii.closeParen else { return nil }
    return ordinaryStringArrayLiteral(
        String(decoding: bytes[1..<(bytes.count - 1)], as: UTF8.self))
}

// Extract the parenthesised body of each call to one manifest API. Manifests
// nest arrays and product references inside those calls, so a regex that
// stops at the first closing parenthesis cannot reliably find a target's
// custom path or a dependency's location.
func callBlocks(named needle: String, in manifest: String) -> [String] {
    scanCallBlocks(named: needle, in: manifest).blocks
}

func testTargetBlocks(in manifest: String) -> [String] {
    callBlocks(named: ".testTarget", in: manifest)
}

func swiftIdentifierStart(_ byte: UInt8) -> Bool {
    (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) || byte == 95
}

func swiftIdentifierContinue(_ byte: UInt8) -> Bool {
    swiftIdentifierStart(byte) || (byte >= 48 && byte <= 57)
}

// Read type declarations from test source without treating comment or string
// contents as declarations. This uses the same lexical trivia and string
// understanding as the manifest scan: a commented-out suite or a string that
// merely spells `struct SomeTests` must not satisfy a release-validation
// filter, because the validation job would discover the phantom only after
// the plan had succeeded. The scan remains lexical rather than semantic — it
// cannot know whether a real helper type is a test suite — but only source
// structure may satisfy the identifier promise here; the validation job's
// executed-test count remains the behavioral evidence.
func swiftTypeDeclarations(in source: String) -> Set<String> {
    var lexer = SwiftManifestLexer(bytes: Array(source.utf8))
    let bytes = lexer.bytes
    var declarations: Set<String> = []
    var cursor = 0
    while cursor < lexer.count {
        if let end = lexer.skippedCommentEnd(at: cursor) {
            cursor = end
            continue
        }
        if lexer.stringStart(at: cursor) != nil {
            guard let end = lexer.skipString(startingAt: cursor) else { break }
            cursor = end
            continue
        }
        guard swiftIdentifierStart(bytes[cursor]) else {
            cursor += 1
            continue
        }
        let wordStart = cursor
        cursor += 1
        while cursor < lexer.count && swiftIdentifierContinue(bytes[cursor]) {
            cursor += 1
        }
        let word = String(decoding: bytes[wordStart..<cursor], as: UTF8.self)
        guard word == "class" || word == "struct" || word == "enum" ||
            word == "actor" else {
            continue
        }
        var nameCursor = lexer.skippedTriviaEnd(at: cursor, limit: lexer.count)
        guard nameCursor < lexer.count,
              swiftIdentifierStart(bytes[nameCursor]) else { continue }
        let nameStart = nameCursor
        nameCursor += 1
        while nameCursor < lexer.count &&
                swiftIdentifierContinue(bytes[nameCursor]) {
            nameCursor += 1
        }
        declarations.insert(String(
            decoding: bytes[nameStart..<nameCursor], as: UTF8.self))
    }
    return declarations
}

// The test identifiers a release-validation filter may name: whole test
// targets plus the suite types declared inside their source directories.
// Validation filters deliberately do not name individual methods: a release
// must run a complete suite rather than one convenient case from it. Target
// names and custom paths are read through the same lexical argument parser
// as the provenance boundary: labels inside comments, strings or computed
// expressions are data, never a target identity the plan may rely on.
func releaseTestIdentifiers(package: String, checkoutRoot: String,
                            manifest: String)
    -> (identifiers: Set<String>, errors: [String]) {
    var identifiers: Set<String> = []
    var errors: [String] = []
    for block in testTargetBlocks(in: manifest) {
        guard let arguments = callArguments(in: block) else {
            errors.append("a test target whose arguments are not statically scannable")
            continue
        }
        guard let nameExpression = arguments["name"],
              let target = ordinaryStringLiteralSpelling(nameExpression),
              !target.contains("\\") else {
            errors.append("a test target whose name is not statically scannable")
            continue
        }
        identifiers.insert(target)
        var explicitPath: String?
        if let pathExpression = arguments["path"] {
            guard let literalPath = ordinaryStringLiteralSpelling(pathExpression),
                  !literalPath.contains("\\") else {
                errors.append(
                    "test target \(target) has a path that is not statically scannable")
                continue
            }
            explicitPath = literalPath
        }
        let testPath = resolvePath(package, explicitPath ?? "Tests/\(target)")
        let absolutePath = (checkoutRoot as NSString)
            .appendingPathComponent(testPath)
        guard let enumerator = FileManager.default.enumerator(atPath: absolutePath)
        else { continue }
        while let item = enumerator.nextObject() as? String {
            guard item.hasSuffix(".swift") else { continue }
            let filePath = (absolutePath as NSString).appendingPathComponent(item)
            guard let source = try? String(contentsOfFile: filePath,
                                           encoding: .utf8) else { continue }
            identifiers.formUnion(swiftTypeDeclarations(in: source))
        }
    }
    return (identifiers: identifiers, errors: errors)
}

// --- main -------------------------------------------------------------------

var arguments = ProcessInfo.processInfo.arguments
arguments.removeFirst()
func option(_ flag: String) -> String? {
    guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count
    else { return nil }
    return arguments[index + 1]
}
let before = option("--before")
let after = option("--after")
let changedFilesPath = option("--changed-files")
let releaseInfoPath = option("--release-info")

let root = FileManager.default.currentDirectoryPath
let packageDirs = findPackages(root: root).filter { !$0.isEmpty }
let known = Set(packageDirs)

var manifests: [String: String] = [:]
var names: [String: String] = [:]
for package in packageDirs {
    let manifestPath = (root as NSString)
        .appendingPathComponent("\(package)/Package.swift")
    guard let manifest = try? String(contentsOfFile: manifestPath,
                                     encoding: .utf8) else { continue }
    manifests[package] = manifest
    names[package] = groups("Package\\s*\\(\\s*name:\\s*\"([^\"]+)\"",
                            in: manifest).first
        ?? (package as NSString).lastPathComponent
}

var deps: [String: Set<String>] = [:]
var unresolvedDeps: [String: Set<String>] = [:]
var nonExportableDeps: [String: Set<String>] = [:]
var pluginExportInputsByPackage: [String: Set<String>] = [:]
for (package, manifest) in manifests {
    var packageDeps: Set<String> = []
    var missing: Set<String> = []
    var nonExportable: Set<String> = []
    var scanErrors: [String] = []
    let packageScan = scanCallBlocks(named: ".package", in: manifest)
    scanErrors.append(contentsOf: packageScan.errors)
    for block in packageScan.blocks {
        guard let arguments = callArguments(in: block) else {
            nonExportable.insert(
                "a dependency call whose arguments are not statically scannable")
            continue
        }
        if let pathExpression = arguments["path"] {
            if let relative = ordinaryStringLiteralSpelling(pathExpression) {
                if relative.contains("\\") {
                    nonExportable.insert(
                        "dynamic local dependency path \(relative)")
                } else {
                    let resolved = resolvePath(package, relative)
                    if known.contains(resolved) {
                        packageDeps.insert(resolved)
                    } else {
                        missing.insert(resolved)
                    }
                }
            } else {
                // SwiftPM evaluates computed manifest paths when it runs the
                // manifest, so they are not statically knowable checkout
                // paths a release export can prove or mirror-check.
                nonExportable.insert("a dynamic local dependency path")
            }
        } else {
            var identity = "an external dependency with no static literal identity"
            for key in ["url", "id"] {
                if let expression = arguments[key],
                   let literal = ordinaryStringLiteralSpelling(expression) {
                    identity = literal
                    break
                }
            }
            nonExportable.insert(identity)
        }
    }
    // Package dependencies are not the only manifest inputs whose bytes can
    // come from outside the tagged export. A remote binary target is fetched
    // when the build runs; a computed or package-escaping binary path cannot
    // be exported or mirror-checked statically. A literal binary-target path
    // inside its own package is already part of that package's exported tree.
    let binaryScan = scanCallBlocks(named: ".binaryTarget", in: manifest)
    scanErrors.append(contentsOf: binaryScan.errors)
    for block in binaryScan.blocks {
        guard let arguments = callArguments(in: block) else {
            nonExportable.insert(
                "a binary target call whose arguments are not statically scannable")
            continue
        }
        if let urlExpression = arguments["url"] {
            let url = ordinaryStringLiteralSpelling(urlExpression)
                ?? "with a dynamic location"
            nonExportable.insert("remote binary target \(url)")
        } else if let pathExpression = arguments["path"] {
            if let relative = ordinaryStringLiteralSpelling(pathExpression),
               !relative.contains("\\") {
                let resolved = resolvePath(package, relative)
                if relative.hasPrefix("/") ||
                    (resolved != package && !resolved.hasPrefix(package + "/")) {
                    nonExportable.insert(
                        "binary target path \(relative) outside its package")
                }
            } else {
                nonExportable.insert("a dynamic binary target path")
            }
        } else {
            nonExportable.insert("a binary target without a static local path")
        }
    }
    // System-library targets and pkg-config entries resolve against the build
    // host rather than the tagged commit, while unsafe flags can inject search
    // paths or linker inputs the static export cannot enumerate. A release
    // closure must be source-contained and statically inspectable, so these
    // inputs fail planning before any builder starts.
    let systemScan = scanCallBlocks(named: ".systemLibrary", in: manifest)
    scanErrors.append(contentsOf: systemScan.errors)
    if !systemScan.blocks.isEmpty ||
        !groups("pkgConfig\\s*:", in: manifest).isEmpty {
        nonExportable.insert("a system-library or pkg-config build input")
    }
    // Build-tool and compiler plugins are code that runs while the artifact
    // is built. A build tool is publishable only when its exact target is
    // vetted above with the input files its generated commands read; anything
    // else can read host state neither the export nor the two scrubbed builds
    // can bound. Macro targets are compiler plugins and remain unvetted.
    var pluginExportInputs: Set<String> = []
    let pluginScan = scanCallBlocks(named: ".plugin", in: manifest)
    scanErrors.append(contentsOf: pluginScan.errors)
    for block in pluginScan.blocks {
        guard let arguments = callArguments(in: block),
              let nameExpression = arguments["name"],
              let pluginName = ordinaryStringLiteralSpelling(nameExpression),
              !pluginName.contains("\\") else {
            nonExportable.insert(
                "a build-time plugin target whose name is not statically scannable")
            continue
        }
        // A plugin usage names the target it invokes but has no capability
        // argument. The declaration is what identifies the implementation;
        // it is scanned in the package that defines the target.
        guard arguments["capability"] != nil else { continue }
        if let inputs = vettedBuildPluginInputs[package]?[pluginName] {
            pluginExportInputs.formUnion(inputs)
        } else {
            nonExportable.insert("unvetted build-time plugin target \(pluginName)")
        }
    }
    let macroScan = scanCallBlocks(named: ".macro", in: manifest)
    scanErrors.append(contentsOf: macroScan.errors)
    if !macroScan.blocks.isEmpty {
        nonExportable.insert("a compiler macro target")
    }
    // Unsafe flags need the explicit input-free vetting above: every other
    // flag can inject a search path, library, linker object or toolchain
    // detail the tagged export does not carry.
    let unsafeScan = scanCallBlocks(named: ".unsafeFlags", in: manifest)
    scanErrors.append(contentsOf: unsafeScan.errors)
    for block in unsafeScan.blocks {
        guard let flags = unsafeBuildFlags(in: block),
              !flags.isEmpty,
              !flags.contains(where: { !inputFreeUnsafeBuildFlags.contains($0) })
        else {
            nonExportable.insert("unvetted unsafe build flags")
            continue
        }
    }
    if !scanErrors.isEmpty {
        nonExportable.insert(
            "a manifest whose lexical structure is not statically scannable")
    }
    deps[package] = packageDeps
    unresolvedDeps[package] = missing
    nonExportableDeps[package] = nonExportable
    pluginExportInputsByPackage[package] = pluginExportInputs
}

// Plan one registered release against this checkout. The manual workflow
// uses this for the one package being dispatched; `--release-smoke` uses the
// same implementation for every Linux-publishable registration so release
// validation cannot drift away from the real product, dependency and test
// registries between tagged releases.
func planRelease(releaseInfo: String, tag: String?, linuxOnly: Bool,
                 emitOutputs: Bool) {
    func releaseError(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }
    guard let products = releaseProducts[releaseInfo] else {
        releaseError(
            "\(releaseInfo) has no release products (not in releaseProducts)")
    }
    let manifestPath = (root as NSString)
        .appendingPathComponent("\(releaseInfo)/Package.swift")
    guard FileManager.default.fileExists(atPath: manifestPath) else {
        releaseError("\(releaseInfo) has no Package.swift in this checkout")
    }
    // The workflow runs on the public mirror. Even with a checkout missing
    // an unmirrored package (caught above), keep the boundary explicit so a
    // mirrored-path mistake cannot turn release automation into a way to
    // publish a private package's binaries.
    let allowListPath = (root as NSString)
        .appendingPathComponent("GITHUB_MIRROR_ALLOW_LIST.txt")
    guard let allowList = try? String(contentsOfFile: allowListPath,
                                      encoding: .utf8) else {
        releaseError("GITHUB_MIRROR_ALLOW_LIST.txt is missing from this checkout")
    }
    func mirrorPublishes(_ path: String) -> Bool {
        for rawLine in allowList.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let entry = line.split(separator: " ").first.map(String.init)
            else { continue }
            if path == entry || path.hasPrefix(entry + "/") {
                return true
            }
        }
        return false
    }
    if !mirrorPublishes(releaseInfo) {
        releaseError("\(releaseInfo) is not published to the GitHub mirror")
    }
    // A release is only as publishable as its local dependency closure. The
    // mirror omits private packages, so a missing path dependency must fail
    // the plan here rather than after a release matrix has started.
    var dependencyQueue = [releaseInfo]
    var dependenciesSeen: Set<String> = []
    var missingReleaseDeps: Set<String> = []
    var nonExportableReleaseDeps: Set<String> = []
    var releasePluginInputs: Set<String> = []
    while let package = dependencyQueue.popLast() {
        for dependency in deps[package] ?? [] {
            if dependenciesSeen.insert(dependency).inserted {
                dependencyQueue.append(dependency)
            }
        }
        missingReleaseDeps.formUnion(unresolvedDeps[package] ?? [])
        for dependency in nonExportableDeps[package] ?? [] {
            nonExportableReleaseDeps.insert("\(package) depends on \(dependency)")
        }
        releasePluginInputs.formUnion(pluginExportInputsByPackage[package] ?? [])
    }
    if !missingReleaseDeps.isEmpty {
        releaseError("\(releaseInfo) has local dependencies missing from " +
            "this checkout: " + missingReleaseDeps.sorted().joined(separator: ", "))
    }
    // A release must be reproducible from the tagged commit alone. Remote
    // package dependencies and binary targets fetch bytes outside that commit
    // at build time; computed local paths cannot be statically exported or
    // checked against the mirror boundary; system-library/pkg-config inputs
    // resolve against the build host; unvetted plugin or macro code runs with
    // inputs the export cannot enumerate; and unsafe flags can name inputs
    // the static export cannot enumerate. Any one would make the artifact
    // depend on state the release does not carry, so planning fails before any
    // builder starts.
    if !nonExportableReleaseDeps.isEmpty {
        releaseError("\(releaseInfo) has build inputs outside the " +
            "exported tagged commit: " +
            nonExportableReleaseDeps.sorted().joined(separator: ", "))
    }
    // Vetted plugin input files are root-relative checkout paths rather
    // than package roots. Validate them before they join the export: a moved
    // train record or system-call table must fail planning rather than be
    // rediscovered as a missing input by one build inside the matrix.
    let malformedPluginInputs = releasePluginInputs.filter { input in
        let components = input.split(separator: "/", omittingEmptySubsequences: false)
            .map { String($0) }
        return input.isEmpty || input.hasPrefix("/") || input.contains("\\") ||
            input.contains(":") || components.contains("..") ||
            components.contains(".") || resolvePath("", input) != input
    }
    if !malformedPluginInputs.isEmpty {
        releaseError("release plugin input registry carries non-root-relative paths: " +
            malformedPluginInputs.sorted().joined(separator: ", "))
    }
    let missingPluginInputs = releasePluginInputs.filter { input in
        !FileManager.default.fileExists(
            atPath: (root as NSString).appendingPathComponent(input))
    }
    if !missingPluginInputs.isEmpty {
        releaseError("\(releaseInfo) has vetted build-plugin inputs missing " +
            "from this checkout: " +
            missingPluginInputs.sorted().joined(separator: ", "))
    }
    // Checking only the release package against the mirror allow list is not
    // enough in a private checkout: every package its products compile in is
    // part of the published artifact, so an unmirrored path dependency must
    // refuse the release rather than carry private code into a public binary.
    // In the public mirror such a dependency is usually absent and fails
    // above; this check closes the same boundary when the private monorepo
    // can resolve it.
    let exportClosure = dependenciesSeen.union([releaseInfo])
        .union(releasePluginInputs).sorted()
    let unmirroredReleaseDeps = exportClosure.filter {
        $0 != releaseInfo && !mirrorPublishes($0)
    }
    if !unmirroredReleaseDeps.isEmpty {
        releaseError("\(releaseInfo) has local dependencies not published " +
            "to the GitHub mirror: " +
            unmirroredReleaseDeps.joined(separator: ", "))
    }
    // A release tag is `<package-word>-<numeric version>`, e.g.
    // `meshscale-26.11.4`, and the package word is the exact one registered
    // for this package rather than any prefix that satisfies the grammar.
    // Refusing a malformed or wrong-package tag here — before any builder
    // starts — keeps a typo or a mismatched dispatch from burning the whole
    // matrix only to publish one package's binaries under another's release.
    if let tag = tag {
        guard let prefix = releaseTagPrefixes[releaseInfo] else {
            releaseError(
                "\(releaseInfo) has no release tag prefix (not in releaseTagPrefixes)")
        }
        let shape = "^" + NSRegularExpression.escapedPattern(for: prefix) +
            "-[0-9]+\\.[0-9]+(\\.[0-9]+)?(-[A-Za-z0-9.]+)?$"
        let range = NSRange(tag.startIndex..., in: tag)
        let matches = (try? NSRegularExpression(pattern: shape))?
            .firstMatch(in: tag, range: range) != nil
        if !matches {
            releaseError(
                "tag '\(tag)' is not \(prefix)-<major>.<minor>[.patch]")
        }
    }
    // Release products are a hand-maintained allowlist. Check each one
    // against the package manifest before any builder starts: a renamed or
    // removed executable must fail the plan, not the last matrix job. Names
    // become matrix values, artifact names, paths and shell-visible upload
    // arguments, so the registry also refuses anything outside the portable
    // alphanumeric/dash/underscore contract check_release_artifacts.sh relies
    // on rather than letting punctuation become path or option syntax later.
    func portableProductName(_ product: String) -> Bool {
        !product.isEmpty && product.allSatisfy { character in
            character.isASCII &&
                (character.isLetter || character.isNumber ||
                 character == "-" || character == "_")
        }
    }
    let declaredExecutables = Set(groups(
        "\\.executable\\s*\\(\\s*name:\\s*\"([^\"]+)\"",
        in: manifests[releaseInfo] ?? ""))
    var classifiedProducts: Set<String> = []
    for platform in products.keys.sorted() {
        var platformProducts: Set<String> = []
        for product in products[platform] ?? [] {
            if !portableProductName(product) {
                releaseError(
                    "\(releaseInfo) release product '\(product)' is not a portable artifact name")
            }
            if !platformProducts.insert(product).inserted {
                releaseError(
                    "\(releaseInfo) registers release product '\(product)' twice for \(platform)")
            }
            if !declaredExecutables.contains(product) {
                releaseError(
                    "\(releaseInfo) does not declare executable product '\(product)'")
            }
            classifiedProducts.insert(product)
        }
    }
    // Classification must be total in both directions. A newly declared
    // executable cannot drift out of the release contract unnoticed, while a
    // stale or contradictory exclusion cannot hide that drift after the tool
    // is renamed or registered.
    let excludedProducts = Set(releaseProductExclusions[releaseInfo] ?? [])
    for product in excludedProducts {
        if !portableProductName(product) {
            releaseError(
                "\(releaseInfo) excluded product '\(product)' is not a portable artifact name")
        }
        if !declaredExecutables.contains(product) {
            releaseError(
                "\(releaseInfo) excludes undeclared executable product '\(product)'")
        }
    }
    let contradictoryProducts = classifiedProducts.intersection(excludedProducts)
    if !contradictoryProducts.isEmpty {
        releaseError("\(releaseInfo) both releases and excludes executable products: " +
            contradictoryProducts.sorted().joined(separator: ", "))
    }
    let unclassifiedProducts = declaredExecutables
        .subtracting(classifiedProducts)
        .subtracting(excludedProducts)
    if !unclassifiedProducts.isEmpty {
        releaseError("\(releaseInfo) declares executable products with no release classification: " +
            unclassifiedProducts.sorted().joined(separator: ", "))
    }
    // Validation evidence is part of the release plan. A filter renamed away
    // from its test target or suite cannot be left for the validation job to
    // discover after the plan has succeeded: resolve every registration
    // against the tagged checkout before any matrix starts.
    let validationFilters = releaseValidationFilters[releaseInfo] ?? []
    var unknownValidationFilters: [String] = []
    if !validationFilters.isEmpty {
        let validationIdentifierScan = releaseTestIdentifiers(
            package: releaseInfo, checkoutRoot: root,
            manifest: manifests[releaseInfo] ?? "")
        if !validationIdentifierScan.errors.isEmpty {
            releaseError("\(releaseInfo) has validation test-target structure that " +
                "is not statically scannable: " +
                validationIdentifierScan.errors.joined(separator: ", "))
        }
        unknownValidationFilters = validationFilters.filter {
            !validationIdentifierScan.identifiers.contains($0)
        }
    }
    if !unknownValidationFilters.isEmpty {
        releaseError("\(releaseInfo) has release validation filters that " +
            "name no test target or suite type: " +
            unknownValidationFilters.joined(separator: ", "))
    }
    let base: [String: Any] = [
        "name": names[releaseInfo] ?? releaseInfo,
        "path": releaseInfo,
        "slug": slug(releaseInfo),
    ]
    if linuxOnly && (products["linux"] ?? []).isEmpty {
        releaseError("\(releaseInfo) has no Linux products for a GitHub release")
    }
    let macosEntries = (linuxOnly ? [] : (products["macos"] ?? [])).map { product -> [String: Any] in
        var entry = base
        entry["product"] = product
        return entry
    }
    let linuxEntries = (products["linux"] ?? []).flatMap { product in
        linuxRunners.map { runner -> [String: Any] in
            var entry = base
            entry["product"] = product
            entry["runner"] = runner["runner"]
            entry["arch"] = runner["arch"]
            return entry
        }
    }
    var artifactNames: [String] = []
    for entry in macosEntries {
        if let product = entry["product"] as? String {
            artifactNames.append("\(product)-macos-arm64")
        }
    }
    for entry in linuxEntries {
        if let product = entry["product"] as? String,
           let arch = entry["arch"] as? String {
            artifactNames.append("\(product)-linux-\(arch)")
        }
    }
    if emitOutputs {
        emit("macos", macosEntries)
        emit("linux", linuxEntries)
        emit("artifacts", artifactNames)
        emitLines("validations", validationFilters)
        emitLines("release_paths", exportClosure)
    } else {
        print("release-plan-ok=\(releaseInfo)")
    }
}

if let releaseInfo = releaseInfoPath {
    planRelease(releaseInfo: releaseInfo, tag: option("--tag"),
                linuxOnly: arguments.contains("--linux-only"),
                emitOutputs: true)
    exit(0)
}

// Smoke-plan every registration the GitHub release workflow can publish.
// The synthetic fixtures below pin individual planner refusals, but only the
// real checkout can prove that the registry still names declared products,
// mirrored dependency closures, vetted plugin inputs and existing validation
// suites. The GitHub workflow deliberately publishes Linux artifacts only, so
// macOS-only registrations are outside this smoke rather than failures.
if arguments.contains("--release-smoke") {
    func smokeError(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }
    for path in releaseTagPrefixes.keys.sorted() where releaseProducts[path] == nil {
        smokeError("release tag prefix registry names unregistered package \(path)")
    }
    for path in releaseValidationFilters.keys.sorted() where releaseProducts[path] == nil {
        smokeError("release validation registry names unregistered package \(path)")
    }
    for path in releaseProductExclusions.keys.sorted() where releaseProducts[path] == nil {
        smokeError("release exclusion registry names unregistered package \(path)")
    }
    for path in releaseSmokeDeferredPackages.sorted() {
        guard let products = releaseProducts[path],
              !(products["linux"] ?? []).isEmpty else {
            smokeError("deferred release smoke package \(path) is not a registered Linux release")
        }
    }
    var planned: [String] = []
    for path in releaseProducts.keys.sorted() {
        guard let products = releaseProducts[path] else { continue }
        guard let prefix = releaseTagPrefixes[path] else {
            smokeError("\(path) has no release tag prefix (not in releaseTagPrefixes)")
        }
        guard !(products["linux"] ?? []).isEmpty else { continue }
        if releaseSmokeDeferredPackages.contains(path) {
            print("release-plan-deferred=\(path)")
            continue
        }
        planRelease(releaseInfo: path, tag: "\(prefix)-26.11.4",
                    linuxOnly: true, emitOutputs: false)
        planned.append(path)
    }
    if planned.isEmpty {
        smokeError("no Linux-publishable release products are registered")
    }
    print("release-smoke=\(planned.count) Linux release plans validated")
    exit(0)
}

var platforms: [String: Set<String>] = [:]
for package in packageDirs {
    if let plats = coveredPlatforms(package) { platforms[package] = plats }
}
let covered = packageDirs.filter { platforms[$0] != nil }.sorted()

var note = ""
var haveFiles = false
var files: [String] = []
if let listPath = changedFilesPath {
    files = (try? String(contentsOfFile: listPath, encoding: .utf8))?
        .split(separator: "\n").map(String.init) ?? []
    haveFiles = true
} else if let before, let after,
          before != String(repeating: "0", count: 40),
          after != String(repeating: "0", count: 40) {
    do {
        files = try changedFilesGit(before: before, after: after)
        haveFiles = true
    } catch {
        note = "diff \(before)..\(after) failed; " +
            "every covered package counts as dirty"
    }
} else {
    note = "no usable base; every covered package counts as dirty"
}

let dirty: Set<String>
if haveFiles {
    var changed: Set<String> = []
    var outside = 0
    var ciTouched = false
    for file in files {
        if file.hasPrefix(".github/") { ciTouched = true; continue }
        guard let node = ownerPackage(file, packageDirs) else {
            outside += 1
            continue
        }
        // The node itself, so vendored and fixture packages dirty their
        // dependents, plus its covered ancestor when it has one (a fixture
        // belongs to the package it lives in).
        changed.insert(node)
        if let owner = coveredOwner(file, packageDirs, platforms) {
            changed.insert(owner)
        }
    }
    var dirtySet = dependentsClosure(changed, deps)
    if ciTouched {
        dirtySet.formUnion(covered)
        note = "CI itself changed; every covered package counts as dirty"
    }
    dirty = dirtySet
    if note.isEmpty {
        note = "\(files.count) changed files, \(outside) outside packages; " +
            "\(changed.count) directly touched, \(dirty.count) dirty after " +
            "dependent closure"
    }
} else {
    dirty = Set(covered)
}

func pkgEntry(_ path: String) -> [String: Any] {
    [
        "name": names[path] ?? (path as NSString).lastPathComponent,
        "path": path,
        "slug": slug(path),
        "tests": groups("\\.testTarget\\s*\\(", in: manifests[path] ?? "")
            .count > 0,
    ]
}

var macosJobs: [[String: Any]] = []
var iosJobs: [[String: Any]] = []
var linuxJobs: [[String: Any]] = []
var binMacos: [[String: Any]] = []
var binLinux: [[String: Any]] = []
for path in dirty.sorted() {
    guard let plats = platforms[path] else { continue }
    let entry = pkgEntry(path)
    if plats.contains("macos") { macosJobs.append(entry) }
    if plats.contains("ios") { iosJobs.append(entry) }
    if plats.contains("linux") {
        for runner in linuxRunners {
            var job = entry
            job["runner"] = runner["runner"]
            job["arch"] = runner["arch"]
            linuxJobs.append(job)
        }
    }
    let products = releaseProducts[path] ?? [:]
    for product in products["macos"] ?? [] {
        var job = entry
        job["product"] = product
        binMacos.append(job)
    }
    for product in products["linux"] ?? [] {
        for runner in linuxRunners {
            var job = entry
            job["product"] = product
            job["runner"] = runner["runner"]
            job["arch"] = runner["arch"]
            binLinux.append(job)
        }
    }
}

emit("macos", macosJobs)
emit("ios", iosJobs)
emit("linux", linuxJobs)
emit("binaries-macos", binMacos)
emit("binaries-linux", binLinux)

let uncovered = dirty.filter { platforms[$0] == nil }.sorted()
var lines = [note, "",
             "macOS jobs: \(macosJobs.count), iOS jobs: \(iosJobs.count), " +
             "Linux jobs: \(linuxJobs.count), " +
             "binary jobs: \(binMacos.count + binLinux.count)", ""]
if !uncovered.isEmpty {
    lines.append("Dirty but not CI-covered (dependency inputs only):")
    lines += uncovered.map { "  \($0)" }
}
let summary = lines.joined(separator: "\n")
if let summaryPath = ProcessInfo.processInfo
    .environment["GITHUB_STEP_SUMMARY"],
   let handle = FileHandle(forWritingAtPath: summaryPath) {
    handle.seekToEndOfFile()
    handle.write(Data(("## Dirty packages\n\n" + summary + "\n\n```\n"
        + dirty.sorted().joined(separator: "\n") + "\n```\n").utf8))
    handle.closeFile()
}
print(summary)
