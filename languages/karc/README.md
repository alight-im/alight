# KArc

KArc is the C++ hosted language of the Kira Language Framework. Its guide is
`../../docs/languages/Sources/LanguagesDocumentation/KArcGuide.swift`.

## Build

`klf build ../karc --out <dir>` is intended to build the toolchain.

## Validation

The Kira frontend's tests live in `tests/*.kira`. Run them with
`klf test . --unit` from this directory. KLF builds the frontend under test and
provides it and the VM runner to the Kira test process.

`klf test .` also builds the toolchain and runs `corpus/programs.kcore`,
including native and VM programs. The tests in `tests/native.kira` compile
and run native executables; the other execution tests use KLF's VM. The
original definition in `definitions/` remains available for comparison while
the migration is verified.

The Kira frontend also provides `karc format` for C, C++, KRC and header
files. It uses the KLF shared layout and keeps preprocessor directives intact.

The unfinished SQLite target has a pinned build and SQL smoke test in
[validation/sqlite](validation/sqlite/README.md).

This covers a small C++ subset — see the frontend section of `../../docs/languages/Sources/LanguagesDocumentation/KArcGuide.swift` — not C++20
conformance.

