#!/usr/bin/env python3
"""project.pbxproj / .xcodeproj 一致性工具。

XcodeGen 生成工程时，Products PBXGroup 子项按 macOS Foundation 系统 locale 排序（中文产品名 vs
ASCII 测试包），跨机器不稳定，且 LANG/LC_ALL 改不动。除该处外，工程应逐字节可复现。这里对
Products 组 children 排序做规范化；其它任何区块（Build Phase、Scheme、其它 Group）与任何文件的
增删改都不被吸收——由 compare 的逐文件字节比较发现。

用法：
  pbxproj_tools.py normalize <file>          打印规范化后的 pbxproj（只排序 Products 组子项）
  pbxproj_tools.py compare  <repo> <gen>     递归比对两个 .xcodeproj 目录：pbxproj 只规范化 Products
                                             组、其余字节严格；忽略 xcuserdata 与 .DS_Store；文件增删
                                             也报错。发现问题写 stderr 并退出 1，一致退出 0。
  pbxproj_tools.py selftest <pbxproj>        自测：Products 重排=一致；其它重排/内容变更/文件增删=被发现
"""
import os
import re
import shutil
import sys
import tempfile

_GROUP_DECL = re.compile(r"/\* (?P<name>.*?) \*/ = \{")
_IGNORE_FILES = {".DS_Store"}
_IGNORE_DIRS = {"xcuserdata"}


def _children_blocks(lines):
    """返回 [(group_name, start, end)]，start..end 为 children=( 与 ); 之间的子项行区间（左闭右开）。"""
    blocks = []
    current_group = None
    i, n = 0, len(lines)
    while i < n:
        m = _GROUP_DECL.search(lines[i])
        if m:
            current_group = m.group("name")
        if "children = (" in lines[i]:
            start = i + 1
            j = start
            while j < n and lines[j].strip() != ");":
                j += 1
            blocks.append((current_group, start, j))
            i = j
            continue
        i += 1
    return blocks


def normalize(text):
    """只把 Products 组的 children 行按码点排序，其余原样保留。"""
    lines = text.split("\n")
    for name, start, end in _children_blocks(lines):
        if name == "Products":
            lines[start:end] = sorted(lines[start:end])
    return "\n".join(lines)


def _iter_files(root):
    """相对路径 -> 绝对路径；忽略 xcuserdata 目录与 .DS_Store 等用户文件。"""
    out = {}
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = [d for d in dirnames if d not in _IGNORE_DIRS]
        for fn in filenames:
            if fn in _IGNORE_FILES:
                continue
            full = os.path.join(dirpath, fn)
            out[os.path.relpath(full, root)] = full
    return out


def compare_projects(repo_dir, gen_dir):
    """返回问题列表（空=一致）。repo_dir 为仓库内 .xcodeproj，gen_dir 为临时目录全新生成的。"""
    repo, gen = _iter_files(repo_dir), _iter_files(gen_dir)
    repo_set, gen_set = set(repo), set(gen)
    problems = []
    for rel in sorted(gen_set - repo_set):
        problems.append("生成文件缺失（仓库未提交）：%s" % rel)
    for rel in sorted(repo_set - gen_set):
        problems.append("仓库多出旧生成文件（应随 xcodegen 删除）：%s" % rel)
    for rel in sorted(repo_set & gen_set):
        with open(repo[rel], "rb") as f:
            a = f.read()
        with open(gen[rel], "rb") as f:
            b = f.read()
        if a == b:
            continue
        if os.path.basename(rel) == "project.pbxproj":
            if normalize(a.decode("utf-8")) == normalize(b.decode("utf-8")):
                continue  # 仅 Products 组 locale 排序差异，忽略
            problems.append("project.pbxproj 内容不一致（已忽略 Products 组 locale 排序）：%s" % rel)
        else:
            problems.append("文件字节不一致：%s" % rel)
    return problems


def _reverse_products(text):
    lines = text.split("\n")
    for name, start, end in _children_blocks(lines):
        if name == "Products" and end - start >= 2:
            lines[start:end] = list(reversed(lines[start:end]))
            break
    return "\n".join(lines)


def _reverse_first_non_products(text):
    lines = text.split("\n")
    for name, start, end in _children_blocks(lines):
        if name != "Products" and end - start >= 2:
            lines[start:end] = list(reversed(lines[start:end]))
            return "\n".join(lines)
    return None


def _change_content(text):
    # 追加一行伪内容：内容变更，规范化后必然不等
    return text + "\n\t\t/* selftest-content-change */"


def _write(root, rel, data):
    path = os.path.join(root, rel)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(data)


def _selftest(base_path):
    with open(base_path, encoding="utf-8") as f:
        base = f.read()
    nb = normalize(base)

    # --- normalize 层不变量 ---
    a = _reverse_products(base)
    assert a != base, "构造用例 A 失败：Products 组应至少 2 个子项才能重排"
    assert normalize(a) == nb, "仅 Products 组 locale 重排应视为一致，但被判不一致"

    b = _reverse_first_non_products(base)
    assert b is not None, "构造用例 B 失败：找不到可重排的非 Products 组"
    assert normalize(b) != nb, "非 Products 区块重排必须被发现，但被判一致"

    c = _change_content(base)
    assert normalize(c) != nb, "内容变更必须被发现，但被判一致"

    # --- compare 层不变量：构造两个 .xcodeproj 目录 ---
    tmp = tempfile.mkdtemp()
    try:
        scheme = "xcshareddata/xcschemes/CreditCardManager.xcscheme"
        scheme_body = "<Scheme></Scheme>\n"

        def make(sub, pbx=base):
            root = os.path.join(tmp, sub)
            _write(root, "project.pbxproj", pbx)
            _write(root, scheme, scheme_body)
            return root

        # 0) 完全一致 → 无问题
        assert compare_projects(make("r0"), make("g0")) == [], "同内容应无问题"

        # 0b) 仅 Products 组 locale 重排 → 无问题
        assert compare_projects(make("r0b"), make("g0b", pbx=a)) == [], "仅 Products 重排应无问题"

        # 0c) xcuserdata / .DS_Store 只在仓库侧多出 → 被忽略，无问题
        r0c, g0c = make("r0c"), make("g0c")
        _write(r0c, "project.xcworkspace/xcuserdata/u.plist", "x")
        _write(r0c, ".DS_Store", "junk")
        assert compare_projects(r0c, g0c) == [], "xcuserdata/.DS_Store 应被忽略"

        # 1) pbxproj 非 Products 区块重排 → 被发现
        assert compare_projects(make("r1"), make("g1", pbx=b)), "非 Products 重排必须被发现"

        # 2) 生成端新增 Scheme 但仓库缺文件 → 被发现
        r2, g2 = make("r2"), make("g2")
        _write(g2, "xcshareddata/xcschemes/NewScheme.xcscheme", scheme_body)
        assert compare_projects(r2, g2), "生成端多出 Scheme（仓库缺）必须被发现"

        # 3) 仓库多出旧 Scheme → 被发现
        r3, g3 = make("r3"), make("g3")
        _write(r3, "xcshareddata/xcschemes/OldScheme.xcscheme", scheme_body)
        assert compare_projects(r3, g3), "仓库多出旧 Scheme 必须被发现"
    finally:
        shutil.rmtree(tmp, ignore_errors=True)

    print("规范化+目录比对自测通过：Products 重排=一致；非 Products 重排/内容变更/文件增删=被发现；"
          "xcuserdata 与 .DS_Store 被忽略")


def main(argv):
    if len(argv) >= 2:
        cmd = argv[1]
        if cmd == "normalize" and len(argv) == 3:
            with open(argv[2], encoding="utf-8") as f:
                sys.stdout.write(normalize(f.read()))
            return 0
        if cmd == "compare" and len(argv) == 4:
            problems = compare_projects(argv[2], argv[3])
            if problems:
                sys.stderr.write("\n".join(problems) + "\n")
                return 1
            return 0
        if cmd == "selftest" and len(argv) == 3:
            _selftest(argv[2])
            return 0
    sys.stderr.write(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
