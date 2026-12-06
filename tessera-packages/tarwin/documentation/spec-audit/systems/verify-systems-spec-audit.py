#!/usr/bin/env python3
"""Mechanical fidelity checker for the systems specification-audit conversion.

This is the reference implementation of the verification procedure documented
on the `tarwin/spec-audit/systems/conversion-verification` DocKit page. It
compares every nonblank transformed markdown ledger line of spec-audit.md
sections 19 to 35 against the payload lines of the converted DocKit pages,
exactly and in order, and runs the node-boundary, residue, provenance, census
and shard-index scans. Run it from anywhere:

    python3 verify-systems-spec-audit.py [--repo <repository-root>]

Exit status is zero only when every check passes. A failure prints the first
differing line or the offending scan row for the section that drifted. When a
ledger fold changes a systems section, update the affected page, refresh the
census on the verification page and rerun this checker in the same request.
"""

import re
import sys
import glob
import os
import argparse

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))


def repo_root_from(path):
    # tessera-packages/tarwin/documentation/spec-audit/systems -> repo root
    return os.path.abspath(os.path.join(path, "..", "..", "..", "..", ".."))


def load_markdown(md_path):
    with open(md_path) as f:
        return f.read().split("\n")


def find_sections(lines):
    """Return {number: (heading_line, end_line, title, status)} for sections 19-35.

    Lines are 1-based; end_line is the line before the next section heading,
    trimmed of trailing blank lines.
    """
    heads = []
    for i, line in enumerate(lines, 1):
        m = re.match(r"^### §(\d+) (.+?) — (\w+)\s*$", line)
        if m:
            heads.append((i, int(m.group(1)), m.group(2), m.group(3)))
    sections = {}
    for idx, (ln, num, title, status) in enumerate(heads):
        if not 19 <= num <= 35:
            continue
        end = heads[idx + 1][0] - 1 if idx + 1 < len(heads) else len(lines)
        while end > ln and lines[end - 1].strip() == "":
            end -= 1
        sections[num] = (ln, end, title, status)
    return sections


def strip_emphasis(text):
    # Asterisks inside inline code spans are never emphasis.
    spans = []

    def protect(m):
        spans.append(m.group(0))
        return "\x00%d\x00" % (len(spans) - 1)

    text = re.sub(r"`[^`]*`", protect, text)
    # Strong-emphasis delimiters are always removed.
    text = text.replace("**", "")
    # Paired single-asterisk prose emphasis is removed; arithmetic, wildcard
    # and identifier asterisks never match this pattern.
    pat = re.compile(r"(?<![\w*])\*([^*\s](?:[^*]*[^*\s])?)\*(?![\w*])")
    prev = None
    while prev != text:
        prev = text
        text = pat.sub(lambda m: m.group(1), text)
    return re.sub(r"\x00(\d+)\x00", lambda m: spans[int(m.group(1))], text)


def flatten_links(text):
    # [label](target) -> label (target)
    return re.sub(
        r"\[([^\]]*)\]\(([^)]*)\)",
        lambda m: m.group(1) + " (" + m.group(2) + ")",
        text,
    )


def transform_line(line):
    """Transform one markdown ledger line, or return None for a blank line."""
    if line.strip() == "":
        return None
    m = re.match(r"^(\s*)- (.*)$", line)
    if m:
        indent = len(m.group(1))
        mark = "•" if indent == 0 else "◦" if indent == 2 else "▪"
        line = " " * indent + mark + " " + m.group(2)
    return strip_emphasis(flatten_links(line))


def md_payload(lines, num, sections):
    start, end, _, _ = sections[num]
    out = []
    typed = []
    for line in lines[start:end]:
        t = transform_line(line)
        if t is not None:
            out.append(t)
            typed.append(("bullet" if re.match(r"^\s*(•|◦|▪) ", t) else "cont", t))
    return out, typed


def swift_payload(path):
    """Return (payload_lines, block_first_lines, node_count) for one page.

    Payload blocks are the raw DocText blocks after the page's fidelity note;
    the eight-space result-builder indentation is removed and blank lines are
    dropped, matching the documented comparison.
    """
    with open(path) as f:
        src = f.read()
    blocks = [
        m.group(1)
        for m in re.finditer(r'DocText\(#"""\n(.*?)\n\s*"""\#\)', src, re.S)
    ]
    payload_blocks = blocks[1:]
    lines = []
    firsts = []
    for block in payload_blocks:
        first = None
        for raw in block.split("\n"):
            stripped = raw[8:] if raw.startswith("        ") else raw
            if stripped.strip() == "":
                continue
            lines.append(stripped)
            if first is None:
                first = stripped
        firsts.append(first)
    return lines, firsts, len(payload_blocks), src


def check_section(num, lines, sections, path):
    failures = []
    md_lines, md_typed = md_payload(lines, num, sections)
    sw_lines, sw_firsts, node_count, src = swift_payload(path)

    # 1. Line-exact comparison.
    if md_lines != sw_lines:
        for i in range(max(len(md_lines), len(sw_lines))):
            a = md_lines[i] if i < len(md_lines) else "<missing>"
            b = sw_lines[i] if i < len(sw_lines) else "<missing>"
            if a != b:
                failures.append(
                    "payload line %d differs:\n    ledger: %s\n    page:   %s"
                    % (i, a[:120], b[:120])
                )
                break

    # 2. Node boundaries: every payload node starts at a bullet or at a
    # continuation block resuming a parent bullet after a nested list.
    seq = [t for _, t in md_typed]
    for first in sw_firsts:
        if first is None or first.lstrip().startswith(("• ", "◦ ", "▪ ")):
            continue
        try:
            i = seq.index(first)
        except ValueError:
            failures.append("node starts with line absent from ledger: %s" % first[:80])
            continue
        if i > 0 and md_typed[i - 1][0] == "cont":
            indent = len(first) - len(first.lstrip())
            prev = md_typed[i - 1][1]
            if len(prev) - len(prev.lstrip()) <= indent:
                # A continuation resumption is valid only when nested list
                # rows intervene, so the directly preceding continuation line
                # must sit deeper than the node start. A preceding
                # continuation at the same or a shallower indent means the
                # node split in the middle of a bullet's uninterrupted
                # continuation lines.
                failures.append("node splits a bullet continuation: %s" % first[:80])

    # 3. Residue scan.
    for line in sw_lines:
        if "**" in line:
            failures.append("strong-emphasis residue: %s" % line[:80])
        elif re.search(r"\[[^\]]*\]\([^)]*\)", line):
            failures.append("markdown link residue: %s" % line[:80])
        elif re.match(r"^\s*- ", line):
            failures.append("dash bullet residue: %s" % line[:80])

    # 4. Provenance: source range, title, status and metadata attributes.
    start, end, title, status = sections[num]
    m = re.search(r'audit-source-lines", "(\d+)-(\d+)"\)', src)
    if not m or (int(m.group(1)), int(m.group(2))) != (start, end):
        failures.append(
            "audit-source-lines %s does not match ledger span %d-%d"
            % (m.group(0) if m else "missing", start, end)
        )
    tm = re.search(r'@DocPage\(title: "(§%d .+?) — (\w+)"' % num, src)
    if not tm or not tm.group(1).endswith(title) or tm.group(2).lower() != status.lower():
        failures.append("page title or status does not match the ledger heading")
    if 'docAttribute("audit-status", "%s")' % status.lower() not in src:
        failures.append("leading status node lacks a matching audit-status attribute")
    if 'audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md"' not in src:
        failures.append("fidelity note lacks the audit-source-path attribute")

    entries = sum(1 for l in sw_lines if l.startswith("• "))
    nested = sum(1 for l in sw_lines if l.lstrip().startswith(("◦ ", "▪ ")))
    return failures, {
        "entries": entries,
        "nested": nested,
        "lines": len(sw_lines),
        "nodes": node_count,
    }


def check_index(sysdir, sections):
    failures = []
    index_path = os.path.join(sysdir, "SystemsSpecAuditIndex.swift")
    with open(index_path) as f:
        index = f.read()
    for path in sorted(glob.glob(os.path.join(sysdir, "Section*.swift"))):
        with open(path) as f:
            src = f.read()
        m = re.search(r'@DocPage\(title: "(.+?)", path: "(.+?)"\)', src)
        title, page_path = m.group(1), m.group(2)
        if index.count('docLink("%s")' % page_path) != 1:
            failures.append("index does not link %s exactly once" % page_path)
        if title not in index:
            failures.append("index does not name %s" % title[:60])
    return failures


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--repo", default=repo_root_from(SCRIPT_DIR))
    args = parser.parse_args()

    md_path = os.path.join(args.repo, "tessera-packages/tarwin/docs/spec-audit.md")
    sysdir = os.path.join(
        args.repo, "tessera-packages/tarwin/documentation/spec-audit/systems"
    )
    lines = load_markdown(md_path)
    sections = find_sections(lines)

    files = {}
    for path in glob.glob(os.path.join(sysdir, "Section*.swift")):
        m = re.match(r"Section(\d+)", os.path.basename(path))
        if m:
            files[int(m.group(1))] = path

    total_failures = []
    census = {}
    for num in sorted(sections):
        if num not in files:
            total_failures.append("§%d: no converted page" % num)
            continue
        failures, stats = check_section(num, lines, sections, files[num])
        census[num] = stats
        total_failures.extend("§%d: %s" % (num, f) for f in failures)

    total_failures.extend(check_index(sysdir, sections))

    entries = sum(c["entries"] for c in census.values())
    nested = sum(c["nested"] for c in census.values())
    payload_lines = sum(c["lines"] for c in census.values())
    nodes = sum(c["nodes"] for c in census.values())
    print(
        "census: %d entries, %d nested rows, %d payload lines, %d payload nodes"
        % (entries, nested, payload_lines, nodes)
    )
    for num in sorted(census):
        c = census[num]
        print(
            "  §%d: %d entries, %d payload lines, %d payload nodes"
            % (num, c["entries"], c["lines"], c["nodes"])
        )

    if total_failures:
        print("\nFAILURES:")
        for failure in total_failures[:20]:
            print(" ", failure)
        return 1
    print("\nall systems specification-audit conversion checks pass")
    return 0


if __name__ == "__main__":
    sys.exit(main())
