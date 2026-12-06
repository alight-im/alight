#!/usr/bin/env python3
"""Executable fidelity checker for the systems specification-audit conversion.

Reference implementation of the ledger check, node-boundary check, residue
scan, provenance and source-digest scan, shard-index scan, list-level
metadata census and verification-page census scan documented in
`SystemsSpecAuditConversionVerification.swift`. The repository root is
inferred from the checker location and can be overridden with `--repo`; from
the repository root the command is
`python3 tessera-packages/tarwin/documentation/spec-audit/systems/verify-systems-spec-audit.py`.
The checker exits nonzero and prints the first differing line or offending
scan row when any scan fails, so a ledger fold is checked mechanically
rather than by rereading prose. The parse gate, typecheck gate and strict
structural extraction remain separate compiler and `dockit` invocations
because they need the Swift toolchain.

The transformation rules applied to the markdown ledger before comparison:

- top-level dash bullets become `•`, first-level nested dash bullets become
  `◦` and second-level nested dash bullets become `▪`, with the bullet
  marker replaced in place and all indentation preserved;
- continuation lines of an uninterrupted bullet are not transformed at all;
- when a parent bullet resumes after nested rows, that resumed continuation
  block is a separate payload node with no list-level attribute;
- blank markdown lines are dropped (they are layout separation, not
  content);
- markdown strong-emphasis delimiters are removed;
- plain single-asterisk emphasis is removed only when it is paired prose
  emphasis outside backtick code spans;
- markdown links are flattened so `[label](target)` becomes the label alone
  when label and target are identical, and otherwise becomes the label, one
  space and the target in parentheses.

No other citation, identifier, punctuation or line-break evidence is
normalised; backtick code-span delimiters themselves are source text and
are preserved.
"""

import argparse
import hashlib
import os
import re
import sys

SECTION_FILES = {
    19: "Section19DeviceAccessAndKernelSideOfDeviceKitAudit.swift",
    20: "Section20StorageAudit.swift",
    21: "Section21NetworkingAudit.swift",
    22: "Section22GPUAndAcceleratorSupportAudit.swift",
    23: "Section23HypervisorAudit.swift",
    24: "Section24ReferenceVirtualMachineMonitorAudit.swift",
    25: "Section25SecurityAudit.swift",
    26: "Section26PowerAndThermalManagementAudit.swift",
    27: "Section27ProbesAudit.swift",
    28: "Section28ObservabilityAndDebuggingAudit.swift",
    29: "Section29UpdatesAndSoftRebootAudit.swift",
    30: "Section30PanicsWatchdogsAndRecoveryAudit.swift",
    31: "Section31LibTesseraOnTarwinAudit.swift",
    32: "Section32LimitsAudit.swift",
    33: "Section33VersioningAudit.swift",
    34: "Section34ConformanceAndPerformanceAudit.swift",
    35: "Section35DiagnosticsAudit.swift",
}

BULLET_MARKERS = {0: "•", 1: "◦", 2: "▪"}


# Every page in this shard uses the flat `[DocNode]` builder with no
# conditionals or loops, so each top-level builder expression is exactly one
# flat node in strict `dockit` extraction. Counting those expressions
# structurally therefore predicts the extraction census without the Swift
# toolchain; a stale documented census is a conversion failure.
def count_flat_builder_items(src):
    """Count top-level expressions in the DocContentBuilder.build block.

    Strings (raw multiline `#\"\"\"`, raw single-line `#\"\"#` and plain),
    line comments and nested brackets are skipped so punctuation inside
    payload text never affects the count. Chainable modifiers such as
    `.docHeading` do not start a new item.
    """
    m = re.search(r"DocContentBuilder\.build\s*\{", src)
    if not m:
        return 0
    i = m.end()
    n = len(src)
    depth = 1
    items = 0
    expecting_item = True
    while i < n and depth >= 1:
        if src.startswith('#"""', i):
            end = src.find('"""#', i + 4)
            i = (end + 4) if end != -1 else n
            continue
        if src.startswith('"""', i):
            end = src.find('"""', i + 3)
            i = (end + 3) if end != -1 else n
            continue
        c = src[i]
        if c == "/" and i + 1 < n and src[i + 1] == "/":
            end = src.find("\n", i)
            i = (end + 1) if end != -1 else n
            continue
        if c == "#" and src.startswith('#"', i):
            j = i + 2
            while j < n:
                if src[j] == '"' and j + 1 < n and src[j + 1] == "#":
                    break
                j += 1
            i = j + 2
            continue
        if c == '"':
            j = i + 1
            while j < n:
                if src[j] == "\\":
                    j += 2
                    continue
                if src[j] == '"':
                    break
                j += 1
            i = j + 1
            continue
        if c in "{([":
            depth += 1
            expecting_item = False
            i += 1
            continue
        if c in "})]":
            depth -= 1
            i += 1
            continue
        if depth != 1:
            i += 1
            continue
        if c == "\n":
            expecting_item = True
        elif c == ".":
            expecting_item = False
        elif c.isalpha() or c == "_":
            if expecting_item:
                items += 1
                expecting_item = False
            j = i
            while j < n and (src[j].isalnum() or src[j] == "_"):
                j += 1
            i = j
            continue
        i += 1
    return items


failures = []


def fail(check, message):
    failures.append((check, message))
    print(f"FAIL [{check}] {message}")


def map_prose(line, transform):
    """Apply a transformation outside backtick code spans only."""
    parts = re.split(r"(`+[^`]*`+)", line)
    out = []
    for idx, part in enumerate(parts):
        if idx % 2 == 1:
            out.append(part)
        else:
            out.append(transform(part))
    return "".join(out)


def code_span_ranges(line):
    return [(m.start(), m.end()) for m in re.finditer(r"`+[^`]*`+", line)]


def wholly_inside(match, ranges):
    return any(start <= match.start() and match.end() <= end for start, end in ranges)


def markdown_link_matches(line):
    code_spans = code_span_ranges(line)
    return [
        m
        for m in re.finditer(r"\[([^\]]+)\]\(([^)]+)\)", line)
        if not wholly_inside(m, code_spans)
    ]


def flatten_links(line):
    code_spans = code_span_ranges(line)

    def rep(m):
        # A link label may itself contain a code span, as in
        # [`file`](target). Only a match wholly inside a code span is literal
        # text rather than markdown link syntax.
        if wholly_inside(m, code_spans):
            return m.group(0)
        label, target = m.group(1), m.group(2)
        if label == target:
            return label
        return f"{label} ({target})"

    return re.sub(r"\[([^\]]+)\]\(([^)]+)\)", rep, line)


def strip_emphasis(line):
    def strip_prose(prose):
        prose = prose.replace("**", "")
        return re.sub(r"(?<![\w*])\*([^*\n]+)\*(?![\w*])", r"\1", prose)

    return map_prose(line, strip_prose)


def transform_body(body_lines):
    """Transform markdown section body lines into payload nodes.

    Returns a list of (level_or_None, [payload_lines]) in source scan order.
    Each bullet starts a node carrying its zero-based nesting level. A
    continuation line belongs to the deepest open bullet whose minimum
    continuation indentation it satisfies. When that bullet is an ancestor
    of the current node, the resumed parent text starts a continuation node
    with level None rather than being folded into the intervening child.
    """
    nodes = []
    cur = None
    stack = []
    next_bullet_id = 0

    def flush():
        nonlocal cur
        if cur is not None:
            while cur["lines"] and not cur["lines"][-1].strip():
                cur["lines"].pop()
            if cur["lines"]:
                nodes.append((cur["level"], cur["lines"]))
            cur = None

    def start_node(level, lines, bullet_id):
        nonlocal cur
        flush()
        cur = {"level": level, "lines": lines, "bullet": bullet_id}

    for line in body_lines:
        if not line.strip():
            if cur is not None:
                cur["lines"].append("")
            continue

        m = re.match(r"^( *)- (.*)$", line)
        if m:
            indent = len(m.group(1))
            level = indent // 2
            if len(m.group(1)) % 2 != 0 or level not in BULLET_MARKERS:
                fail("node-boundary", f"unsupported systems ledger bullet nesting: {line!r}")
                start_node(-1, [line], None)
                continue
            while stack and stack[-1]["level"] >= level:
                stack.pop()
            bullet = {
                "id": next_bullet_id,
                "level": level,
                "continuation_indent": indent + 2,
            }
            next_bullet_id += 1
            stack.append(bullet)
            newline = " " * indent + BULLET_MARKERS[level] + " " + m.group(2)
            start_node(level, [newline], bullet["id"])
            continue

        indent = len(line) - len(line.lstrip(" "))
        target_index = None
        for i in range(len(stack) - 1, -1, -1):
            if stack[i]["continuation_indent"] <= indent:
                target_index = i
                break

        if target_index is None:
            # There are no unbulleted informative bodies in the systems
            # shard. Mark the row with the impossible level -1 so the Swift
            # comparison fails even when a conversion made the same mistake.
            if cur is None or cur["level"] != -1:
                fail("node-boundary", f"unbulleted systems ledger line outside a bullet: {line!r}")
                start_node(-1, [line], None)
            else:
                cur["lines"].append(line)
            continue

        target = stack[target_index]
        del stack[target_index + 1 :]
        if cur is not None and cur["bullet"] == target["id"]:
            cur["lines"].append(line)
        else:
            start_node(None, [line], target["id"])

    flush()

    final = []
    for level, lines in nodes:
        transformed = []
        for ln in lines:
            if not ln.strip():
                continue
            transformed.append(strip_emphasis(flatten_links(ln)))
        if transformed:
            final.append((level, transformed))
    return final


def read_lines(path):
    with open(path, encoding="utf-8") as f:
        return f.read().split("\n")


def source_span_digest(md_lines, start, end):
    """Digest the inclusive 1-based source span in canonical LF form."""
    canonical = "".join(f"{line}\n" for line in md_lines[start - 1 : end])
    return hashlib.sha256(canonical.encode("utf-8")).hexdigest()


def section_spans(md_lines):
    """Map section number to (start, end) 1-based inclusive line spans.

    The span starts at the `### §N` heading line and ends at the final
    nonblank line before the next section heading.
    """
    heads = []
    for i, ln in enumerate(md_lines):
        m = re.match(r"^### §(\d+) ", ln)
        if m:
            heads.append((int(m.group(1)), i))
    spans = {}
    for idx, (num, hline) in enumerate(heads):
        end = heads[idx + 1][1] if idx + 1 < len(heads) else len(md_lines)
        last = end - 1
        while last > hline and not md_lines[last].strip():
            last -= 1
        spans[num] = (hline + 1, last + 1)
    return spans


def extract_swift_blocks(text):
    """Extract every raw-string DocText block as (level_or_None, [lines]).

    Plain-string DocText nodes (the leading status node) are not raw-string
    blocks and do not appear here. The first raw block in every section page
    is the fidelity note; callers compare only the blocks after it.
    """
    pattern = re.compile(
        r'DocText\(#"""\n(.*?)\n\s*"""#\)((?:\n\s*\.docAttribute\("[^"]+", "[^"]+"\))*)',
        re.S,
    )
    blocks = []
    for m in pattern.finditer(text):
        content = m.group(1)
        attrs = m.group(2) or ""
        lines = []
        for ln in content.split("\n"):
            if ln.startswith("        "):
                lines.append(ln[8:])
            else:
                lines.append(ln)
        level = None
        lm = re.search(r'docAttribute\("audit-list-level", "(\d)"\)', attrs)
        if lm:
            level = int(lm.group(1))
        blocks.append((level, [line for line in lines if line.strip()]))
    return blocks


def check_section(num, md_lines, span, shard_dir):
    path = os.path.join(shard_dir, SECTION_FILES[num])
    if not os.path.exists(path):
        fail("presence", f"§{num}: missing {SECTION_FILES[num]}")
        return None
    with open(path, encoding="utf-8") as f:
        text = f.read()

    start, end = span
    body = md_lines[start:end]
    md_nodes = transform_body(body)
    blocks = extract_swift_blocks(text)
    payload = blocks[1:]

    # Ledger check and node-boundary check.
    if len(payload) != len(md_nodes):
        fail(
            "ledger",
            f"§{num}: payload node count {len(payload)} != markdown node count {len(md_nodes)}",
        )
    else:
        for i, ((mlvl, mlines), (slvl, slines)) in enumerate(zip(md_nodes, payload)):
            if mlvl != slvl:
                fail(
                    "node-boundary",
                    f"§{num} node {i}: markdown list level {mlvl} != swift list level {slvl}",
                )
            if mlines != slines:
                for j in range(max(len(mlines), len(slines))):
                    a = mlines[j] if j < len(mlines) else "<missing>"
                    b = slines[j] if j < len(slines) else "<missing>"
                    if a != b:
                        fail(
                            "ledger",
                            f"§{num} node {i} line {j}:\n  markdown: {a!r}\n  payload : {b!r}",
                        )
                        break

    # Residue scan: no markdown residue may survive in payload lines.
    for i, (_, slines) in enumerate(payload):
        for ln in slines:
            prose = re.sub(r"`+[^`]*`+", "", ln)
            if "**" in prose:
                fail("residue", f"§{num} node {i}: strong-emphasis delimiter residue: {ln!r}")
            if markdown_link_matches(ln):
                fail("residue", f"§{num} node {i}: inline-link residue: {ln!r}")
            if re.match(r"^( *)- ", ln):
                fail("residue", f"§{num} node {i}: dash bullet residue: {ln!r}")
            if re.search(r"(?<![\w*])\*[^*\n]+\*(?![\w*])", prose):
                fail("residue", f"§{num} node {i}: prose emphasis residue: {ln!r}")

    # Provenance scan: span metadata, page title, status node, doc comment.
    want_span_en = f"{start}–{end}"
    if f"lines {want_span_en}" not in text:
        fail("provenance", f"§{num}: visible source span lines {want_span_en} missing")
    if f'"audit-source-lines", "{start}-{end}"' not in text:
        fail("provenance", f"§{num}: audit-source-lines metadata {start}-{end} missing")

    digest = source_span_digest(md_lines, start, end)
    digest_matches = re.findall(r'docAttribute\("audit-source-sha256", "([0-9a-f]{64})"\)', text)
    if digest_matches != [digest]:
        found = digest_matches[0] if digest_matches else "<missing>"
        fail(
            "source-digest",
            f"§{num}: audit-source-sha256 metadata {found} != recomputed {digest} "
            f"({len(digest_matches)} digest attributes)",
        )

    heading = md_lines[start - 1]
    hm = re.match(r"^### §\d+ (.*) — (\w+)$", heading)
    tm = re.search(r'@DocPage\(title: "([^"]+)", path: "([^"]+)"\)', text)
    if not hm:
        fail("provenance", f"§{num}: unparseable markdown heading {heading!r}")
        return md_nodes, None, None, None
    title_part, status = hm.group(1), hm.group(2)
    want_title = f"§{num} {title_part} — {status}"
    if not tm:
        fail("provenance", f"§{num}: no @DocPage attribute found")
    elif tm.group(1) != want_title:
        fail("provenance", f"§{num}: page title {tm.group(1)!r} != {want_title!r}")

    sm = re.search(r'DocText\("Status: (\w+)"\)\s*\n\s*\.docAttribute\("audit-status", "(\w+)"\)', text)
    if not sm:
        fail("provenance", f"§{num}: leading status node missing")
    elif sm.group(1).lower() != status.lower() or sm.group(2) != status.lower():
        fail(
            "provenance",
            f"§{num}: status node {sm.group(1)!r}/{sm.group(2)!r} != heading status {status!r}",
        )
    lines = text.split("\n")
    if len(lines) < 3 or f"Status: {status}." not in lines[2]:
        fail("provenance", f"§{num}: documentation comment status mismatch")
    return md_nodes, tm.group(1) if tm else None, tm.group(2) if tm else None, status


def parse_int(text):
    return int(text.replace(",", ""))


def main():
    inferred_repo = os.path.abspath(os.path.join(os.path.dirname(__file__), "../../../../.."))
    parser = argparse.ArgumentParser(description="Verify the systems specification-audit DocKit conversion")
    parser.add_argument("--repo", default=inferred_repo, help="repository root (default: inferred from checker location)")
    args = parser.parse_args()
    repo = os.path.abspath(args.repo)
    md_path = os.path.join(repo, "tessera-packages/tarwin/docs/spec-audit.md")
    shard_dir = os.path.join(repo, "tessera-packages/tarwin/documentation/spec-audit/systems")

    md_lines = read_lines(md_path)
    spans = section_spans(md_lines)
    for num in sorted(SECTION_FILES):
        if num not in spans:
            fail("provenance", f"§{num}: no markdown heading found")

    level_census = {0: 0, 1: 0, 2: 0}
    total_nodes = 0
    total_lines = 0
    continuation_count = 0
    per_section = {}
    page_meta = {}
    for num in sorted(SECTION_FILES):
        if num not in spans:
            continue
        result = check_section(num, md_lines, spans[num], shard_dir)
        if result is None:
            continue
        md_nodes, title, docpath, status = result
        page_meta[num] = (title, docpath, status)
        nnodes = len(md_nodes)
        nlines = sum(len(lines) for _, lines in md_nodes)
        ntop = sum(1 for level, _ in md_nodes if level == 0)
        per_section[num] = (ntop, nlines, nnodes)
        total_nodes += nnodes
        total_lines += nlines
        continuation_count += sum(1 for level, _ in md_nodes if level is None)
        for level, _ in md_nodes:
            if level in BULLET_MARKERS:
                level_census[level] += 1

    # Shard-index scan: the index names every section page exactly once with
    # the same title, status and canonical path.
    index_path = os.path.join(shard_dir, "SystemsSpecAuditIndex.swift")
    if not os.path.exists(index_path):
        fail("shard-index", "SystemsSpecAuditIndex.swift missing")
    else:
        with open(index_path, encoding="utf-8") as f:
            index_text = f.read()
        for num, (title, docpath, status) in sorted(page_meta.items()):
            if title is None or docpath is None:
                continue
            if index_text.count(f'.docLink("{docpath}")') != 1:
                fail("shard-index", f"§{num}: index docLink {docpath} count != 1")
            want_link_text = f"{title}. DocKit path `{docpath}`."
            if index_text.count(want_link_text) != 1:
                fail(
                    "shard-index",
                    f"§{num}: index visible link text {want_link_text!r} count != 1",
                )

    # List-level metadata census in the Swift sources must equal the
    # markdown-derived census. Continuation nodes must have no attribute.
    attr_census = {0: 0, 1: 0, 2: 0}
    for num in sorted(SECTION_FILES):
        path = os.path.join(shard_dir, SECTION_FILES[num])
        if not os.path.exists(path):
            continue
        with open(path, encoding="utf-8") as f:
            text = f.read()
        for lm in re.finditer(r'docAttribute\("audit-list-level", "(\d)"\)', text):
            attr_census[int(lm.group(1))] += 1
    for level in (0, 1, 2):
        if attr_census[level] != level_census.get(level, 0):
            fail(
                "list-level-census",
                f"level {level}: {attr_census[level]} attributes != {level_census.get(level, 0)} markdown rows",
            )

    # The verification page census must agree with the markdown-derived
    # census, so a stale count is a conversion failure rather than a fact.
    verify_path = os.path.join(shard_dir, "SystemsSpecAuditConversionVerification.swift")
    if not os.path.exists(verify_path):
        fail("verification-census", "SystemsSpecAuditConversionVerification.swift missing")
    else:
        with open(verify_path, encoding="utf-8") as f:
            vtext = f.read()

        cm = re.search(
            r"exactly (\d+) `audit-list-level` attributes at level `0`, (\d+) at level `1` and (\d+) at level `2`, "
            r"with no list-level attribute on the (\d+) continuation blocks",
            vtext,
        )
        if not cm:
            fail("verification-census", "list-level census sentence missing from verification page")
        else:
            documented = {0: int(cm.group(1)), 1: int(cm.group(2)), 2: int(cm.group(3))}
            for level in (0, 1, 2):
                if documented[level] != level_census.get(level, 0):
                    fail(
                        "verification-census",
                        f"documented level {level} census {documented[level]} != actual {level_census.get(level, 0)}",
                    )
            if int(cm.group(4)) != continuation_count:
                fail(
                    "verification-census",
                    f"documented continuation blocks {cm.group(4)} != actual {continuation_count}",
                )

        sm = re.search(
            r"carries ([\d,]+) top-level audit ledger entries and ([\d,]+) nested audit list rows: "
            r"([\d,]+) first-level rows and ([\d,]+) second-level rows",
            vtext,
        )
        if not sm:
            fail("verification-census", "ledger-entry census sentence missing from verification page")
        else:
            expectations = [
                ("top-level entries", parse_int(sm.group(1)), level_census[0]),
                ("nested rows", parse_int(sm.group(2)), level_census[1] + level_census[2]),
                ("first-level rows", parse_int(sm.group(3)), level_census[1]),
                ("second-level rows", parse_int(sm.group(4)), level_census[2]),
            ]
            for label, documented, actual in expectations:
                if documented != actual:
                    fail("verification-census", f"documented {label} {documented} != actual {actual}")

        bm = re.search(r"Those bullets start ([\d,]+) payload nodes", vtext)
        bullet_nodes = sum(level_census.values())
        if not bm:
            fail("verification-census", "bullet payload-node sentence missing from verification page")
        elif parse_int(bm.group(1)) != bullet_nodes:
            fail(
                "verification-census",
                f"documented bullet payload nodes {bm.group(1)} != actual {bullet_nodes}",
            )

        xm = re.search(r"(\d+) parent continuation blocks", vtext)
        if not xm:
            fail("verification-census", "continuation-block census sentence missing from verification page")
        elif int(xm.group(1)) != continuation_count:
            fail(
                "verification-census",
                f"documented parent continuation blocks {xm.group(1)} != actual {continuation_count}",
            )

        tm = re.search(r"giving ([\d,]+) payload nodes and ([\d,]+) nonblank transformed payload lines", vtext)
        if not tm:
            fail("verification-census", "payload totals sentence missing from verification page")
        else:
            if parse_int(tm.group(1)) != total_nodes:
                fail("verification-census", f"documented payload nodes {tm.group(1)} != actual {total_nodes}")
            if parse_int(tm.group(2)) != total_lines:
                fail(
                    "verification-census",
                    f"documented payload lines {tm.group(2)} != actual {total_lines}",
                )

        for num, (ntop, nlines, nnodes) in sorted(per_section.items()):
            pm = re.search(rf"§{num} [^\n]*: {ntop} entries, {nlines:,} payload lines, {nnodes} payload nodes", vtext)
            if not pm:
                fail(
                    "verification-census",
                    f"§{num}: documented census row missing or stale "
                    f"(expected {ntop} entries, {nlines} payload lines, {nnodes} payload nodes)",
                )

        # The strict-extraction census is metadata rather than ledger
        # fidelity, but a stale count hides failed refreshes. This shard's
        # pages are flat text pages, so the expected flat-node count is the
        # structural count of top-level builder expressions across the
        # shard's Swift sources.
        fm = re.search(r"strict `dockit` extraction produces ([\d,]+) pages and ([\d,]+) flat nodes", vtext)
        if not fm:
            fail("verification-census", "strict-extraction census missing from verification page")
        else:
            page_count = 0
            flat_nodes = 0
            for name in sorted(os.listdir(shard_dir)):
                if not name.endswith(".swift"):
                    continue
                with open(os.path.join(shard_dir, name), encoding="utf-8") as f:
                    text = f.read()
                pages = len(re.findall(r"(?m)^@DocPage\(", text))
                items = count_flat_builder_items(text)
                page_count += pages
                flat_nodes += items
                if pages != 1:
                    fail("flat-node-census", f"{name}: {pages} @DocPage declarations != 1")
                if items == 0:
                    fail("flat-node-census", f"{name}: no flat builder items found")
            if parse_int(fm.group(1)) != page_count:
                fail(
                    "verification-census",
                    f"documented strict page count {fm.group(1)} != shard @DocPage count {page_count}",
                )
            if parse_int(fm.group(2)) != flat_nodes:
                fail(
                    "verification-census",
                    f"documented strict flat-node count {fm.group(2)} != structural census {flat_nodes}",
                )

    if failures:
        print(f"\n{len(failures)} check failure(s)")
        return 1
    print(
        f"all checks pass: {total_nodes} payload nodes, {total_lines} nonblank payload lines, "
        f"list-level census {level_census[0]}/{level_census[1]}/{level_census[2]}, "
        f"{continuation_count} continuation blocks, source digests verified"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
