#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把 Swift 源码里的中文字面量包装成 L("…")，实现三语界面。

规则：
- 只处理普通单行字符串字面量（跳过注释、三引号多行串、raw string、UTF-8 标识符片段）；
- 含插值 \(x) 的字面量拆成 L("前缀") + "\(x)" + L("后缀") 的拼接，避免格式化符类型问题；
- 「看起来像逻辑/配置」的行（比较、UserDefaults key、字典 key、case 分支等）默认不动并打印出来，
  由人工逐条决定，避免把内部标识符当成界面文案翻译掉。

用法：python3 tools/i18n_apply.py [--dry-run]
"""
import glob
import os
import re
import sys

SRC_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "src")
CJK = re.compile(r'[\u4e00-\u9fff]')
RISKY = re.compile(
    r'==|!=|UserDefaults|forKey|\bkey:|\.contains\(|hasPrefix|hasSuffix|rawValue|'
    r'\bcase\b|switch |NSLocalizedString|tag:|\.name ==|\.title ==')
SKIP_FILES = {"L10n.swift", "L10nTable.swift", "L10nTableA.swift", "L10nTableB.swift", "L10nTableC.swift"}


def scan_strings(src):
    """返回 [(start, end, raw_content, multiline)]，start/end 为含引号的范围。"""
    out = []
    i, n = 0, len(src)
    while i < n:
        c = src[i]
        # 注释
        if c == "/" and i + 1 < n:
            if src[i + 1] == "/":
                j = src.find("\n", i)
                i = n if j < 0 else j + 1
                continue
            if src[i + 1] == "*":
                j = src.find("*/", i + 2)
                i = n if j < 0 else j + 2
                continue
        # 字符串
        if c == '"':
            triple = src[i:i + 3] == '"""'
            q = 3 if triple else 1
            j = i + q
            while j < n:
                if src[j] == "\\":
                    j += 2
                    continue
                if triple:
                    if src[j:j + 3] == '"""':
                        j += 3
                        break
                else:
                    if src[j] == '"':
                        j += 1
                        break
                    if src[j] == "\n":      # 非法单行串，防御性退出
                        break
                j += 1
            content = src[i + q:j - q] if j - q > i else ""
            out.append((i, j, content, triple))
            i = j
            continue
        i += 1
    return out


def balanced_split(content):
    """按顶层 \( … ) 切分，返回 [("lit", text) | ("expr", code)]。"""
    parts, buf, i = [], [], 0
    while i < len(content):
        if content[i] == "\\" and i + 1 < len(content):
            if content[i + 1] == "(":
                if buf:
                    parts.append(("lit", "".join(buf)))
                    buf = []
                depth, j = 0, i + 1
                while j < len(content):
                    ch = content[j]
                    if ch == "(":
                        depth += 1
                    elif ch == ")":
                        depth -= 1
                        if depth == 0:
                            break
                    j += 1
                parts.append(("expr", content[i + 2:j]))
                i = j + 1
                continue
            buf.append(content[i])
            buf.append(content[i + 1])
            i += 2
            continue
        buf.append(content[i])
        i += 1
    if buf:
        parts.append(("lit", "".join(buf)))
    return parts


def wrap(content):
    parts = balanced_split(content)
    has_expr = any(k == "expr" for k, _ in parts)
    if not has_expr:
        return 'L("%s")' % content
    segs = []
    for kind, text in parts:
        if kind == "lit":
            if CJK.search(text):
                segs.append('L("%s")' % text)
            else:
                segs.append('"%s"' % text)
        else:
            segs.append('"\\(%s)"' % text)
    return " + ".join(segs)


def main():
    dry = "--dry-run" in sys.argv
    skipped = []
    changed_files = 0
    total = 0
    for path in sorted(glob.glob(os.path.join(SRC_DIR, "*.swift"))):
        name = os.path.basename(path)
        if name in SKIP_FILES:
            continue
        src = open(path, encoding="utf-8").read()
        lines = src.split("\n")
        line_starts = [0]
        for ln in lines:
            line_starts.append(line_starts[-1] + len(ln) + 1)

        def line_of(pos):
            lo, hi = 0, len(line_starts) - 1
            while lo < hi:
                mid = (lo + hi + 1) // 2
                if line_starts[mid] <= pos:
                    lo = mid
                else:
                    hi = mid - 1
            return lo

        edits = []
        for start, end, content, multiline in scan_strings(src):
            if multiline or not CJK.search(content):
                continue
            ln = line_of(start)
            text = lines[ln]
            if RISKY.search(text):
                skipped.append((name, ln + 1, content, text.strip()))
                continue
            edits.append((start, end, wrap(content)))

        if not edits:
            continue
        for start, end, new in sorted(edits, reverse=True):
            src = src[:start] + new + src[end:]
        total += len(edits)
        changed_files += 1
        if not dry:
            open(path, "w", encoding="utf-8").write(src)

    print("已包装字面量: %d 处，改动文件 %d 个%s" % (total, changed_files, "（dry-run，未写回）" if dry else ""))
    if skipped:
        print("\n跳过（疑似逻辑/配置，需人工判断）: %d 处" % len(skipped))
        for name, ln, content, text in skipped:
            print("  %s:%d  %s\n      %s" % (name, ln, content, text))


if __name__ == "__main__":
    main()
