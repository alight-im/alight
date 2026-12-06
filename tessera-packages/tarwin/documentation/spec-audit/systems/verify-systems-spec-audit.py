#!/usr/bin/env python3
"""Executable fidelity checker for the systems specification-audit conversion.

Reference implementation of the ledger check, node-boundary check,
list-structure scan, provenance and source-digest scan, shard-index scan,
list-level metadata census, typed-list census and flat-node census documented
in `SystemsSpecAuditConversionVerification.swift`. The repository root is
inferred from the checker location and can be overridden with `--repo`; from
the repository root the command is
`python3 tessera-packages/tarwin/documentation/spec-audit/systems/verify-systems-spec-audit.py`.
The checker exits nonzero and prints the first differing line or offending
scan row when any scan fails, so a ledger fold is checked mechanically rather
than by rereading prose. The parse gate, typecheck gate and strict structural
extraction remain separate compiler and `dockit` invocations because they need
the Swift toolchain.

The transformation rules applied to the markdown ledger before comparison:

- markdown list indentation and the dash marker are structural data: a
  top-level `-` payload is a DocKit markdown node with list level `1` and
  zero-based `audit-list-level` `0`, a two-space nested `-` is list level `2`
  and `audit-list-level` `1`, and a four-space nested `-` is list level `3`
  and `audit-list-level` `2`;
- the first payload line is the source text after that structural dash marker;
- continuation lines of an uninterrupted bullet are not transformed at all:
  their source indentation is part of the payload and is preserved;
- when a parent bullet resumes after nested rows, that resumed continuation
  block is a separate unlisted payload node; its minimum continuation
  indentation is structural data represented by `audit-continuation-level`
  metadata and removed from the payload, while deeper indentation is exact;
- blank markdown lines are dropped (they are layout separation, not content);
- inline markdown is not transformed at all. Code-span delimiters, emphasis
  delimiters, link labels, link targets, arithmetic asterisks and wildcard
  asterisks remain exact source text inside `DocMarkdown` payload nodes.

No citation, identifier, punctuation or line-break evidence is normalised.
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

BULLET_LEVELS = {0, 1, 2}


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
    `.docHeading`, `.docListItem` and `.docAttribute` do not start a new item.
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


def continuation_indent(level):
    return level * 2 + 2


def strip_continuation(line, level):
    indent = continuation_indent(level)
    if not line.startswith(" " * indent):
        fail(
            "node-boundary",
            f"continuation line under-indented for parent level {level}: {line!r}",
        )
        return line
    return line[indent:]


def transform_body(body_lines):
    """Transform markdown section body lines into payload nodes.

    Returns (zero_based_bullet_level_or_None,
    zero_based_continuation_level_or_None, [payload_lines]) in source scan
    order. Each bullet starts a node carrying its zero-based nesting level. A
    continuation line belongs to the deepest open bullet whose minimum
    continuation indentation it satisfies. When that bullet is an ancestor of
    the current node, the resumed parent text starts an unlisted continuation
    node rather than being folded into the intervening child. The parent
    continuation indentation is structural data: it is removed from every
    payload line and represented by `audit-continuation-level` metadata so
    documentation extraction cannot normalise the evidence away. Inline
    markdown remains exact. Only structural list indentation and the dash
    marker are removed from the first line of a bullet because they are
    represented by typed DocKit list metadata.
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
                nodes.append((cur["level"], cur["continuation_level"], cur["lines"]))
            cur = None

    def start_node(level, continuation_level, lines, bullet_id):
        nonlocal cur
        flush()
        cur = {
            "level": level,
            "continuation_level": continuation_level,
            "lines": lines,
            "bullet": bullet_id,
        }

    for line in body_lines:
        if not line.strip():
            if cur is not None:
                cur["lines"].append("")
            continue

        m = re.match(r"^( *)- (.*)$", line)
        if m:
            indent = len(m.group(1))
            level = indent // 2
            if len(m.group(1)) % 2 != 0 or level not in BULLET_LEVELS:
                fail("node-boundary", f"unsupported systems ledger bullet nesting: {line!r}")
                start_node(-1, None, [line], None)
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
            start_node(level, None, [m.group(2)], bullet["id"])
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
                start_node(-1, None, [line], None)
            else:
                cur["lines"].append(line)
            continue

        target = stack[target_index]
        del stack[target_index + 1 :]
        if cur is not None and cur["bullet"] == target["id"]:
            if cur["level"] is None:
                cur["lines"].append(strip_continuation(line, target["level"]))
            else:
                cur["lines"].append(line)
        else:
            start_node(
                None,
                target["level"],
                [strip_continuation(line, target["level"])],
                target["id"],
            )

    flush()

    final = []
    for level, continuation_level, lines in nodes:
        transformed = [line for line in lines if line.strip()]
        if transformed:
            final.append((level, continuation_level, transformed))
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
    """Extract every `DocMarkdown` payload block.

    Returns (zero_based_level_or_None, typed_doc_list_level_or_None,
    zero_based_continuation_level_or_None, [lines]). Plain-string status
    nodes and `DocText` scaffolding are not payload and do not appear here.
    """
    pattern = re.compile(
        r'DocMarkdown\(#"""\n(.*?)\n[ \t]*"""#\)'
        r'((?:\n[ \t]*\.(?:docListItem\([^\n)]*\)|docAttribute\("[^"]+", "[^"]+"\)))*)',
        re.S,
    )
    blocks = []
    for m in pattern.finditer(text):
        content = m.group(1)
        modifiers = m.group(2) or ""
        lines = []
        for ln in content.split("\n"):
            if ln.startswith("        "):
                lines.append(ln[8:])
            else:
                lines.append(ln)
        level = None
        lm = re.search(r'docAttribute\("audit-list-level", "(\d)"\)', modifiers)
        if lm:
            level = int(lm.group(1))
        typed_level = None
        tm = re.search(r'docListItem\(level: (\d+)\)', modifiers)
        if tm:
            typed_level = int(tm.group(1))
        continuation_level = None
        cm = re.search(r'docAttribute\("audit-continuation-level", "(\d)"\)', modifiers)
        if cm:
            continuation_level = int(cm.group(1))
        blocks.append((level, typed_level, continuation_level, [line for line in lines if line.strip()]))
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
    payload = extract_swift_blocks(text)

    # Ledger check, node-boundary check and typed-list check.
    if len(payload) != len(md_nodes):
        fail(
            "ledger",
            f"§{num}: payload node count {len(payload)} != markdown node count {len(md_nodes)}",
        )
    else:
        for i, ((mlvl, mcont, mlines), (slvl, typed_level, scont, slines)) in enumerate(zip(md_nodes, payload)):
            if mlvl != slvl:
                fail(
                    "node-boundary",
                    f"§{num} node {i}: markdown list level {mlvl} != swift audit list level {slvl}",
                )
            if mcont != scont:
                fail(
                    "node-boundary",
                    f"§{num} node {i}: markdown continuation level {mcont} != swift continuation level {scont}",
                )
            want_typed_level = None if mlvl is None else mlvl + 1
            if typed_level != want_typed_level:
                fail(
                    "list-structure",
                    f"§{num} node {i}: DocKit list level {typed_level} != expected {want_typed_level}",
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

    # List-structure scan: no payload may carry the old visible substitution
    # glyphs as list markers. Continuation nodes are unlisted by construction;
    # the typed-level comparison above rejects list metadata on them.
    for i, (level, typed_level, continuation_level, slines) in enumerate(payload):
        if slines and re.match(r"^\s*[•◦▪] ", slines[0]):
            fail("list-structure", f"§{num} node {i}: visible substitute bullet residue: {slines[0]!r}")
        if level is not None and level not in BULLET_LEVELS:
            fail("list-structure", f"§{num} node {i}: unsupported audit-list-level {level}")
        if level is None and continuation_level is None:
            fail("list-structure", f"§{num} node {i}: continuation node lacks audit-continuation-level metadata")
        if level is not None and continuation_level is not None:
            fail("list-structure", f"§{num} node {i}: bullet node unexpectedly carries continuation metadata")

    # Provenance scan: span metadata, source digest, page title, status node,
    # documentation comment.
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
    source_lines = text.split("\n")
    if len(source_lines) < 4 or f"Status: {status}." not in source_lines[2]:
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
        nlines = sum(len(lines) for _, _, lines in md_nodes)
        ntop = sum(1 for level, _, _ in md_nodes if level == 0)
        per_section[num] = (ntop, nlines, nnodes)
        total_nodes += nnodes
        total_lines += nlines
        continuation_count += sum(1 for level, _, _ in md_nodes if level is None)
        for level, _, _ in md_nodes:
            if level in BULLET_LEVELS:
                level_census[level] += 1

    # Shard-index scan: the index names every section page exactly once with
    # the same title, status and canonical path.
    index_path = os.path.join(shard_dir, "SystemsSpecAuditIndex.swift")
    if not os.path.exists(index_path):
        fail("shard-index", "SystemsSpecAuditIndex.swift missing")
    else:
        with open(index_path, encoding="utf-8") as f:
            index_text = f.read()
        for num, (title, docpath, _) in sorted(page_meta.items()):
            if title is None or docpath is None:
                continue
            if index_text.count(f'destination: "doc:{docpath}"') != 1:
                fail("shard-index", f"§{num}: index destination doc:{docpath} count != 1")
            want_link_text = f"{title}. DocKit path `{docpath}`."
            if index_text.count(want_link_text) != 1:
                fail(
                    "shard-index",
                    f"§{num}: index visible link text {want_link_text!r} count != 1",
                )

    # List-level metadata and typed DocKit list censuses in the Swift sources
    # must equal the markdown-derived census.
    attr_census = {0: 0, 1: 0, 2: 0}
    typed_census = {1: 0, 2: 0, 3: 0}
    continuation_attribute_count = 0
    for num in sorted(SECTION_FILES):
        path = os.path.join(shard_dir, SECTION_FILES[num])
        if not os.path.exists(path):
            continue
        with open(path, encoding="utf-8") as f:
            text = f.read()
        for lm in re.finditer(r'docAttribute\("audit-list-level", "(\d)"\)', text):
            attr_census[int(lm.group(1))] += 1
        for tm in re.finditer(r'docListItem\(level: (\d+)\)', text):
            typed_census[int(tm.group(1))] += 1
        continuation_attribute_count += len(re.findall(r'docAttribute\("audit-continuation-level", "\d"\)', text))
    if continuation_attribute_count != continuation_count:
        fail(
            "list-level-census",
            f"continuation attributes {continuation_attribute_count} != {continuation_count} markdown continuation blocks",
        )
    for level in (0, 1, 2):
        if attr_census[level] != level_census.get(level, 0):
            fail(
                "list-level-census",
                f"level {level}: {attr_census[level]} attributes != {level_census.get(level, 0)} markdown rows",
            )
        typed_level = level + 1
        if typed_census[typed_level] != level_census.get(level, 0):
            fail(
                "list-level-census",
                f"DocKit list level {typed_level}: {typed_census[typed_level]} items != {level_census.get(level, 0)} markdown rows",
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
            r"exactly (\d+) `audit-list-level` attributes at level `0`, (\d+) at level `1` and (\d+) at level `2`.*?"
            r"exactly (\d+) `audit-continuation-level` attributes on the (\d+)(?: unlisted)? parent continuation blocks",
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
                    f"documented continuation attributes {cm.group(4)} != actual {continuation_count}",
                )
            if int(cm.group(5)) != continuation_count:
                fail(
                    "verification-census",
                    f"documented continuation blocks {cm.group(5)} != actual {continuation_count}",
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

        xm = re.search(r"(\d+) parent continuation blocks that resume", vtext)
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

    # Flat-node census: every shard page uses the flat builder, so the
    # strict-extraction census is the count of top-level builder expressions
    # across every page. The documented page and node counts on the
    # verification page must equal the structural census exactly.
    flat_pages = 0
    flat_nodes = 0
    if os.path.isdir(shard_dir):
        for name in sorted(os.listdir(shard_dir)):
            if not name.endswith(".swift"):
                continue
            with open(os.path.join(shard_dir, name), encoding="utf-8") as f:
                text = f.read()
            pages = len(re.findall(r"(?m)^@DocPage\(", text))
            items = count_flat_builder_items(text)
            flat_pages += pages
            flat_nodes += items
            if pages != 1:
                fail("flat-node-census", f"{name}: {pages} @DocPage declarations != 1")
            if items == 0:
                fail("flat-node-census", f"{name}: no flat builder items found")
    if os.path.exists(verify_path):
        with open(verify_path, encoding="utf-8") as f:
            vtext = f.read()
        em = re.search(r"produces ([\d,]+) pages and ([\d,]+) flat nodes", vtext)
        if not em:
            fail("flat-node-census", "extraction census sentence missing from verification page")
        else:
            if parse_int(em.group(1)) != flat_pages:
                fail(
                    "flat-node-census",
                    f"documented extraction pages {em.group(1)} != structural census {flat_pages}",
                )
            if parse_int(em.group(2)) != flat_nodes:
                fail(
                    "flat-node-census",
                    f"documented flat nodes {em.group(2)} != structural census {flat_nodes}",
                )

    if failures:
        print(f"\n{len(failures)} check failure(s)")
        return 1
    print(
        f"all checks pass: {total_nodes} payload nodes, {total_lines} nonblank payload lines, "
        f"list-level census {level_census[0]}/{level_census[1]}/{level_census[2]}, "
        f"typed list census {typed_census[1]}/{typed_census[2]}/{typed_census[3]}, "
        f"{continuation_count} continuation blocks, source digests verified, "
        f"flat-node census {flat_pages} pages/{flat_nodes} nodes"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
