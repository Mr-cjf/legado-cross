#!/usr/bin/env python3
"""modu-ui-handoff/flows.json 静态校验（仅 Python 3 标准库）。

用法:
  python validate_flows.py [--list-runtime] [flows.json]

不传路径时读取脚本同目录的 flows.json，可在任意工作目录执行。
prototype 与 fixtures 路径均相对 flows.json 所在目录解析。

校验内容:
  - JSON 合法性、重复键、顶层字段
  - 固定 8 个视图 ID、ID 唯一、视图/流程/转移/用例/状态键引用
  - prototype 与 fixtures 文件存在且可读取，fixture 为合法 JSON
  - prototype HTML 中 script/link/img 引用的本地资源真实存在
  - 节点的五类锚点字段（至少一类，可同时存在）:
      anchors          字面串必须命中真实 DOM（HTMLParser 解析出的元素标签、
                       属性名/属性值与可见文本）
      sourceAnchors    {文件: [子串…]}，文件必须存在且子串在该文件的非注释区命中
      rewrittenAnchors [{file, contains, replaces, note}]，同 sourceAnchors，
                       replaces 记录被改写的旧锚点
      runtime          [{anchor, action, expect}] 动态断言，只能在浏览器中执行，
                       仅校验字段完整并计数，静态不判通过/失败
      removedAnchors   [{anchor, reason}] 已删除且无替代的旧锚点，仅校验字段完整
  - anchors + sourceAnchors（含 rewrittenAnchors）+ runtime + removedAnchors
    的条数合计应等于迁移前的锚点总数

注释（HTML/JS/CSS）不计入通过：DOM 锚点只在源码或注释中命中视为失败，源码定位
锚点只在注释中命中也视为失败。错误信息附带源码定位信息（文件:行号）。
本脚本不是 UI 或交互验收；runtime 断言留待浏览器验收逐条执行。

退出码: 0 通过；1 校验失败；2 读取或解析失败。
"""
from __future__ import annotations

import json
import re
import sys
from html.parser import HTMLParser
from pathlib import Path

EXPECTED_VIEWS = (
    "VIEW-SHELF",
    "VIEW-DISCOVER",
    "VIEW-LIST",
    "VIEW-SEARCH",
    "VIEW-DETAIL",
    "VIEW-READER",
    "VIEW-SOURCES",
    "VIEW-IMPORT",
)
MIN_ANCHOR_LEN = 3


def _is_text(value):
    return isinstance(value, str) and bool(value.strip())


class _DomCollector(HTMLParser):
    """解析 HTML，只收集真实 DOM 的元素标签、属性与可见文本。

    HTML 注释单独记录用于诊断；script/style 内容不进入 DOM 语料，而是作为
    内联源码收集，仅用于定位信息输出。
    """

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.tags = set()
        self.attr_names = set()
        self.attr_pairs = set()
        self.texts = []
        self.comments = []
        self.resources = []
        self.inline_sources = []
        self._raw_stack = []

    def _record_attrs(self, attrs):
        for name, value in attrs:
            self.attr_names.add(name)
            if value is None:
                self.attr_pairs.add(name)
            else:
                self.attr_pairs.add(f'{name}="{value}"')
                self.attr_pairs.add(f"{name}='{value}'")
                self.attr_pairs.add(f"{name}={value}")

    def handle_starttag(self, tag, attrs):
        self.tags.add(tag)
        self._record_attrs(attrs)
        line = self.getpos()[0]
        for name, value in attrs:
            if name == "src" and tag in ("script", "img"):
                self.resources.append((tag, name, value, line))
            elif name == "href" and tag == "link":
                self.resources.append((tag, name, value, line))
        if tag in ("script", "style"):
            self._raw_stack.append([tag, [], line])

    def handle_startendtag(self, tag, attrs):
        self.handle_starttag(tag, attrs)
        if self._raw_stack and self._raw_stack[-1][0] == tag:
            self._flush_raw()

    def handle_data(self, data):
        if self._raw_stack:
            self._raw_stack[-1][1].append(data)
        elif data.strip():
            self.texts.append(data.strip())

    def handle_comment(self, data):
        self.comments.append((self.getpos()[0], data))

    def handle_endtag(self, tag):
        if self._raw_stack and self._raw_stack[-1][0] == tag:
            self._flush_raw()

    def _flush_raw(self):
        tag, chunks, line = self._raw_stack.pop()
        text = "".join(chunks)
        if text.strip():
            kind = "js" if tag == "script" else "css"
            self.inline_sources.append((kind, text, line))


class _DomCorpus:
    """多个 HTML 文档汇总后的真实 DOM 语料。"""

    def __init__(self):
        self.tags = set()
        self.attr_names = set()
        self.attr_pairs = set()
        self.texts = []

    def merge(self, doc):
        self.tags.update(doc.tags)
        self.attr_names.update(doc.attr_names)
        self.attr_pairs.update(doc.attr_pairs)
        self.texts.extend(doc.texts)

    def contains(self, value):
        if value in self.tags or value in self.attr_names or value in self.attr_pairs:
            return True
        return any(value in text for text in self.texts)


def _js_comment_spans(text):
    """返回 JS 文本中的注释区间 [(start, end, kind)]，跳过字符串字面量。"""
    spans = []
    i = 0
    n = len(text)
    quote = None
    while i < n:
        ch = text[i]
        if quote:
            if ch == "\\":
                i += 2
                continue
            if ch == quote:
                quote = None
            i += 1
            continue
        if ch in "'\"`":
            quote = ch
            i += 1
            continue
        if ch == "/" and i + 1 < n:
            nxt = text[i + 1]
            if nxt == "/":
                start = i
                i += 2
                while i < n and text[i] not in "\r\n":
                    i += 1
                spans.append((start, i, "line"))
                continue
            if nxt == "*":
                start = i
                end = text.find("*/", i + 2)
                i = n if end == -1 else end + 2
                spans.append((start, i, "block"))
                continue
        i += 1
    return spans


def _css_comment_spans(text):
    return [
        (m.start(), m.end(), "block")
        for m in re.finditer(r"/\*.*?\*/", text, re.S)
    ]


class _SourceFile:
    __slots__ = ("rel", "kind", "text", "comment_spans")

    def __init__(self, rel, kind, text):
        self.rel = rel
        self.kind = kind
        self.text = text
        if kind == "js":
            self.comment_spans = _js_comment_spans(text)
        elif kind == "css":
            self.comment_spans = _css_comment_spans(text)
        else:
            self.comment_spans = []


def _referenced_html_paths(data, base_dir):
    """收集 flows.json 中引用的其他本地 .html 路径（例如 index.html）。"""
    found = []
    seen = set()
    base_root = base_dir.resolve()

    def walk(obj):
        if isinstance(obj, str):
            for match in re.finditer(r"[A-Za-z0-9_./-]+\.html", obj):
                raw = match.group(0)
                if (
                    raw.startswith(("/", "\\", "~"))
                    or "://" in raw
                    or re.match(r"^[A-Za-z]:", raw)
                    or any(part == ".." for part in re.split(r"[\\/]+", raw))
                ):
                    continue
                path = (base_dir / raw).resolve()
                if base_root not in path.parents or not path.is_file():
                    continue
                if path not in seen:
                    seen.add(path)
                    found.append(path)
        elif isinstance(obj, dict):
            for value in obj.values():
                walk(value)
        elif isinstance(obj, list):
            for value in obj:
                walk(value)

    walk(data)
    return found


def _find_source_hits(sources, needle):
    """在 JS/CSS 源码中定位锚点，返回 [(rel, line, kind, in_comment)]。"""
    hits = []
    for source in sources:
        start = 0
        while True:
            idx = source.text.find(needle, start)
            if idx == -1:
                break
            in_comment = any(a <= idx < b for a, b, _ in source.comment_spans)
            line = source.text.count("\n", 0, idx) + 1
            hits.append((source.rel, line, source.kind, in_comment))
            start = idx + max(1, len(needle))
            if len(hits) >= 50:
                return hits
    return hits


def _load_json(path):
    duplicates = []

    def hook(pairs):
        obj = {}
        for key, value in pairs:
            if key in obj:
                duplicates.append(key)
            obj[key] = value
        return obj

    try:
        text = path.read_text(encoding="utf-8")
    except OSError as exc:
        raise ValueError(f"无法读取 {path}: {exc}") from exc
    except UnicodeDecodeError as exc:
        raise ValueError(f"{path}: 不是有效 UTF-8: {exc}") from exc
    try:
        data = json.loads(text, object_pairs_hook=hook)
    except json.JSONDecodeError as exc:
        raise ValueError(f"{path}:{exc.lineno}:{exc.colno}: {exc.msg}") from exc
    return data, duplicates


def validate(data, base_dir, duplicate_keys=()):
    errors = [f"JSON 对象存在重复键: {key}" for key in duplicate_keys]
    stats = {
        "views": 0,
        "flows": 0,
        "transitions": 0,
        "cases": 0,
        "fixtures": 0,
        "anchors": 0,
        "anchorsPassed": 0,
        "anchorsFailed": 0,
        "sourceAnchors": 0,
        "sourcePassed": 0,
        "sourceFailed": 0,
        "rewrittenAnchors": 0,
        "runtime": 0,
        "removedAnchors": 0,
        "runtimeEntries": [],
    }

    if not isinstance(data, dict):
        return errors + ["顶层: 必须为 JSON 对象"], stats

    def err(path, message):
        errors.append(f"{path}: {message}")

    def check_text(value, path, label="必须为非空字符串"):
        if not _is_text(value):
            err(path, label)
            return False
        return True

    def check_str_list(value, path):
        if not isinstance(value, list) or not value:
            err(path, "必须为非空字符串列表")
            return False
        ok = True
        for i, item in enumerate(value):
            if not check_text(item, f"{path}[{i}]"):
                ok = False
        return ok

    def obj_field(name):
        value = data.get(name)
        if not isinstance(value, dict):
            err(name, "必须为对象")
            return {}
        return value

    def list_field(name):
        value = data.get(name)
        if not isinstance(value, list) or not value:
            err(name, "必须为非空列表")
            return []
        return value

    def resolve_relative(raw, path):
        if not check_text(raw, path, "必须为非空相对路径"):
            return None
        value = raw.strip()
        if (
            value.startswith(("/", "\\", "~"))
            or "://" in value
            or re.match(r"^[A-Za-z]:", value)
        ):
            err(path, f"必须是相对路径: {value}")
            return None
        if any(part == ".." for part in re.split(r"[\\/]+", value)):
            err(path, f"路径不能包含 ..: {value}")
            return None
        return base_dir / value

    for key in ("schema", "version"):
        check_text(data.get(key), f"顶层.{key}")
    if "generatedAt" in data:
        check_text(data.get("generatedAt"), "顶层.generatedAt")

    boundary = obj_field("boundary")
    id_policy = obj_field("idPolicy")
    state_keys = obj_field("stateKeys")
    views = obj_field("views")
    flows = list_field("flows")
    cases = list_field("cases")
    bindings = obj_field("bindings")

    # 原型路径与 HTML 读取（真实 DOM 语料 + 资源引用 + 源码定位）
    prototype = bindings.get("prototype")
    proto_label = prototype if isinstance(prototype, str) else repr(prototype)
    if "prototype" not in boundary:
        err("boundary.prototype", "缺少字段")
    elif boundary.get("prototype") != prototype:
        err("boundary.prototype", "必须与 bindings.prototype 一致")

    base_root = base_dir.resolve()

    def display_rel(path):
        try:
            return path.resolve().relative_to(base_root).as_posix()
        except ValueError:
            return str(path)

    dom = _DomCorpus()
    dom_ready = False
    html_comments = []  # (rel, line, text)
    sources = []  # _SourceFile
    loaded_sources = set()
    proto_path = resolve_relative(prototype, "bindings.prototype")
    html_paths = []
    if proto_path is not None:
        html_paths.append(proto_path.resolve())
    for extra in _referenced_html_paths(data, base_dir):
        if extra.resolve() not in html_paths:
            html_paths.append(extra.resolve())

    def load_source(path, kind, rel):
        key = path.resolve()
        if key in loaded_sources:
            return
        loaded_sources.add(key)
        try:
            text = path.read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError) as exc:
            err("资源引用", f"无法读取 {rel}: {exc}")
            return
        sources.append(_SourceFile(rel, kind, text))

    for html_path in html_paths:
        rel_html = display_rel(html_path)
        is_proto = proto_path is not None and html_path.resolve() == proto_path.resolve()
        label = "bindings.prototype" if is_proto else f"html.{rel_html}"
        if not html_path.is_file():
            if is_proto:
                err("bindings.prototype", f"文件不存在: {prototype}")
            else:
                err(label, "文件不存在")
            continue
        try:
            raw_html = html_path.read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError) as exc:
            err(label, f"无法读取 {rel_html}: {exc}")
            continue
        if is_proto and not raw_html.strip():
            err("bindings.prototype", f"文件为空: {prototype}")
            continue
        collector = _DomCollector()
        try:
            collector.feed(raw_html)
            collector.close()
        except Exception as exc:  # noqa: BLE001 - HTMLParser 可能抛出多种解析异常
            err(label, f"HTML 解析失败 {rel_html}: {exc}")
            continue
        dom.merge(collector)
        dom_ready = True
        for line, text in collector.comments:
            html_comments.append((rel_html, line, text))
        for index, (kind, text, line) in enumerate(collector.inline_sources, 1):
            sources.append(_SourceFile(f"{rel_html}#inline-{kind}-{index}:{line}", kind, text))

        # 单独校验本地资源引用：script src / link href / img src
        for tag, attr, value, line in collector.resources:
            if value is None:
                continue
            ref = value.strip()
            if (
                not ref
                or ref.startswith("#")
                or ref.startswith("data:")
                or ref.startswith("//")
                or "://" in ref
                or ref.lower().startswith(("mailto:", "tel:", "javascript:"))
            ):
                continue
            rel_clean = ref.split("#", 1)[0].split("?", 1)[0]
            target = (html_path.parent / rel_clean).resolve()
            if base_root not in target.parents and target != base_root:
                err("资源引用", f"引用路径越出交接目录: {ref}（{rel_html}:{line}）")
                continue
            if not target.is_file():
                err("资源引用", f"引用的本地资源不存在: {ref}（{rel_html}:{line}）")
                continue
            suffix = target.suffix.lower()
            if suffix in (".js", ".css"):
                load_source(target, suffix[1:], display_rel(target))

    # 锚点检查
    anchor_count = 0
    anchors_passed = 0
    anchors_failed = 0
    source_count = 0
    source_passed = 0
    source_failed = 0
    rewritten_count = 0
    runtime_count = 0
    removed_count = 0
    runtime_entries = []

    def format_source_hits(hits):
        parts = []
        for rel, line, _kind, _in_comment in hits[:3]:
            parts.append(f"{rel}:{line}")
        text = "、".join(parts)
        if len(hits) > 3:
            text += f" 等 {len(hits)} 处"
        return text

    def check_anchor(anchor, path):
        nonlocal anchor_count, anchors_passed, anchors_failed
        if not _is_text(anchor) or len(anchor.strip()) < MIN_ANCHOR_LEN:
            err(path, f"锚点必须为至少 {MIN_ANCHOR_LEN} 个字符的非空字符串")
            return
        value = anchor.strip()
        anchor_count += 1
        if not dom_ready:
            # 原型文件缺失或无法解析，相关错误已单独记录
            anchors_failed += 1
            return
        if dom.contains(value):
            anchors_passed += 1
            return
        anchors_failed += 1

        hits = _find_source_hits(sources, value)
        code_hits = [hit for hit in hits if not hit[3]]
        comment_hits = [hit for hit in hits if hit[3]]
        if code_hits:
            kinds = {hit[2] for hit in code_hits}
            label = "JS" if kinds == {"js"} else "CSS" if kinds == {"css"} else "JS/CSS"
            err(
                path,
                f"锚点仅出现在 {label} 源码中，未找到对应 DOM: {value!r}"
                f"（{format_source_hits(code_hits)}）；源码引用只作定位信息，不计入通过",
            )
            return
        if comment_hits:
            kinds = {hit[2] for hit in comment_hits}
            label = "JS" if kinds == {"js"} else "CSS" if kinds == {"css"} else "JS/CSS"
            err(
                path,
                f"锚点仅出现在 {label} 注释中，未找到对应 DOM: {value!r}"
                f"（{format_source_hits(comment_hits)}）；注释不计入 DOM",
            )
            return
        html_comment_hit = None
        for rel, line, text in html_comments:
            if value in text:
                html_comment_hit = (rel, line)
                break
        if html_comment_hit is not None:
            rel, line = html_comment_hit
            err(
                path,
                f"锚点仅出现在 HTML 注释中，未找到对应 DOM: {value!r}（{rel}:{line}）；注释不计入 DOM",
            )
            return
        err(path, f"锚点在真实 DOM 中未找到: {value!r}（{proto_label}）")

    def check_anchor_list(anchors, path):
        if not isinstance(anchors, list) or not anchors:
            err(path, "anchors 必须为非空字符串列表")
            return
        for i, anchor in enumerate(anchors):
            check_anchor(anchor, f"{path}[{i}]")

    def source_for(file_rel, path):
        """按相对路径取源码文件（不存在/越界/类型不符时报错返回 None）。"""
        if not _is_text(file_rel):
            err(path, "必须为非空相对路径字符串")
            return None
        value = file_rel.strip()
        if (
            value.startswith(("/", "\\", "~"))
            or "://" in value
            or re.match(r"^[A-Za-z]:", value)
            or any(part == ".." for part in re.split(r"[\\/]+", value))
        ):
            err(path, f"必须是交接目录内的相对路径: {value}")
            return None
        target = (base_dir / value).resolve()
        if base_root not in target.parents:
            err(path, f"路径越出交接目录: {value}")
            return None
        if not target.is_file():
            err(path, f"文件不存在: {value}")
            return None
        rel = display_rel(target)
        for source in sources:
            if source.rel == rel:
                return source
        suffix = target.suffix.lower().lstrip(".")
        load_source(target, suffix if suffix in ("js", "css") else "other", rel)
        return sources[-1] if sources and sources[-1].rel == rel else None

    def check_source_anchor(file_rel, contains, path):
        """源码定位锚点：文件存在，且子串在该文件的非注释区命中。"""
        nonlocal source_count, source_passed, source_failed
        source = source_for(file_rel, f"{path}→file")
        ok_needle = _is_text(contains) and len(contains.strip()) >= MIN_ANCHOR_LEN
        if not ok_needle:
            err(f"{path}→contains", f"必须为至少 {MIN_ANCHOR_LEN} 个字符的非空字符串")
        if source is None or not ok_needle:
            source_count += 1
            source_failed += 1
            return
        needle = contains.strip()
        source_count += 1
        code_hits = []
        comment_hits = []
        start = 0
        while True:
            idx = source.text.find(needle, start)
            if idx == -1:
                break
            line = source.text.count("\n", 0, idx) + 1
            in_comment = any(a <= idx < b for a, b, _ in source.comment_spans)
            (comment_hits if in_comment else code_hits).append(line)
            start = idx + max(1, len(needle))
        if code_hits:
            source_passed += 1
            return
        source_failed += 1
        if comment_hits:
            err(
                path,
                f"源码锚点仅命中注释、不计入通过: {needle!r}（{source.rel}:{comment_hits[0]}）",
            )
            return
        others = [
            f"{rel}:{line}"
            for rel, line, _kind, in_comment in _find_source_hits(sources, needle)
            if not in_comment and rel != source.rel
        ]
        hint = f"；其他源码文件命中: {'、'.join(others[:3])}" if others else ""
        err(path, f"源码锚点未在 {source.rel} 的非注释区找到: {needle!r}{hint}")

    def check_source_anchor_map(value, path):
        if not isinstance(value, dict) or not value:
            err(path, "sourceAnchors 必须为 {文件: [子串…]} 非空对象")
            return
        for file_rel, needles in value.items():
            fp = f"{path}[{file_rel}]"
            if not isinstance(needles, list) or not needles:
                err(fp, "必须为非空字符串列表")
                continue
            for i, needle in enumerate(needles):
                check_source_anchor(file_rel, needle, f"{fp}[{i}]")

    def check_rewritten(value, path):
        nonlocal rewritten_count
        if not isinstance(value, list) or not value:
            err(path, "rewrittenAnchors 必须为 {file, contains, replaces, note} 非空列表")
            return
        for i, item in enumerate(value):
            ip = f"{path}[{i}]"
            if not isinstance(item, dict):
                err(ip, "必须为对象")
                continue
            rewritten_count += 1
            check_source_anchor(item.get("file"), item.get("contains"), f"{ip}.contains")
            for field in ("replaces", "note"):
                check_text(item.get(field), f"{ip}.{field}")

    def check_runtime(value, path):
        nonlocal runtime_count
        if not isinstance(value, list) or not value:
            err(path, "runtime 必须为 {anchor, action, expect} 非空列表")
            return
        for i, item in enumerate(value):
            ip = f"{path}[{i}]"
            if not isinstance(item, dict):
                err(ip, "必须为对象")
                continue
            runtime_count += 1
            check_text(item.get("anchor"), f"{ip}.anchor")
            check_text(item.get("action"), f"{ip}.action")
            check_text(item.get("expect"), f"{ip}.expect")
            runtime_entries.append((ip, item.get("anchor"), item.get("action")))

    def check_removed(value, path):
        nonlocal removed_count
        if not isinstance(value, list) or not value:
            err(path, "removedAnchors 必须为 {anchor, reason} 非空列表")
            return
        for i, item in enumerate(value):
            ip = f"{path}[{i}]"
            if not isinstance(item, dict):
                err(ip, "必须为对象")
                continue
            removed_count += 1
            check_text(item.get("anchor"), f"{ip}.anchor")
            check_text(item.get("reason"), f"{ip}.reason")

    def check_node_anchors(node, path, legacy_anchor_key=None):
        """节点的五类锚点字段：各自独立校验计数，至少存在一类。"""
        present = False
        if legacy_anchor_key is not None and legacy_anchor_key in node:
            check_anchor(node.get(legacy_anchor_key), f"{path}.{legacy_anchor_key}")
            present = True
        if "anchors" in node:
            check_anchor_list(node.get("anchors"), f"{path}.anchors")
            present = True
        if "sourceAnchors" in node:
            check_source_anchor_map(node.get("sourceAnchors"), f"{path}.sourceAnchors")
            present = True
        if "rewrittenAnchors" in node:
            check_rewritten(node.get("rewrittenAnchors"), f"{path}.rewrittenAnchors")
            present = True
        if "runtime" in node:
            check_runtime(node.get("runtime"), f"{path}.runtime")
            present = True
        if "removedAnchors" in node:
            check_removed(node.get("removedAnchors"), f"{path}.removedAnchors")
            present = True
        if not present:
            err(
                path,
                "缺少锚点字段：anchors / sourceAnchors / rewrittenAnchors / runtime / "
                "removedAnchors 至少需要一类",
            )

    # fixtures 声明与文件
    declared_fixtures = boundary.get("fixtures")
    fixture_paths = []
    if not isinstance(declared_fixtures, list) or not declared_fixtures:
        err("boundary.fixtures", "必须为非空相对路径列表")
        declared_fixtures = []
    for i, raw in enumerate(declared_fixtures):
        path = f"boundary.fixtures[{i}]"
        if not check_text(raw, path):
            continue
        rel = raw.strip()
        if rel in fixture_paths:
            err(path, f"重复的 fixture 路径 {rel}")
            continue
        target = resolve_relative(rel, path)
        if target is None:
            continue
        if not target.is_file():
            err(path, f"文件不存在: {rel}")
        else:
            try:
                json.loads(target.read_text(encoding="utf-8"))
            except OSError as exc:
                err(path, f"无法读取 {rel}: {exc}")
            except UnicodeDecodeError as exc:
                err(path, f"不是有效 UTF-8: {rel}: {exc}")
            except json.JSONDecodeError as exc:
                err(path, f"JSON 解析失败 {rel}:{exc.lineno}:{exc.colno}: {exc.msg}")
        fixture_paths.append(rel)

    binding_fixtures = bindings.get("fixtures")
    if not isinstance(binding_fixtures, dict) or not binding_fixtures:
        err("bindings.fixtures", "必须为非空对象")
    else:
        mapped = set()
        for key, raw in binding_fixtures.items():
            path = f"bindings.fixtures.{key}"
            if not check_text(raw, path):
                continue
            rel = raw.strip()
            mapped.add(rel)
            if key != Path(rel).name:
                err(path, f"键应为文件名 {Path(rel).name}")
            if rel not in fixture_paths:
                err(path, f"未在 boundary.fixtures 声明: {rel}")
        missing = sorted(set(fixture_paths) - mapped)
        if missing:
            err("bindings.fixtures", "缺少声明: " + ", ".join(missing))

    # 状态键与锚点
    storage = state_keys.get("storage")
    persistent = state_keys.get("persistent")
    ephemeral = state_keys.get("ephemeral")
    if not isinstance(storage, dict):
        err("stateKeys.storage", "必须为对象")
        storage = {}
    if not isinstance(persistent, dict) or not persistent:
        err("stateKeys.persistent", "必须为非空对象")
        persistent = {}
    if not isinstance(ephemeral, dict) or not ephemeral:
        err("stateKeys.ephemeral", "必须为非空对象")
        ephemeral = {}
    check_text(storage.get("key"), "stateKeys.storage.key")
    check_node_anchors(storage, "stateKeys.storage", legacy_anchor_key="anchor")
    if _is_text(storage.get("key")) and bindings.get("storageKey") != storage.get("key"):
        err("bindings.storageKey", "必须与 stateKeys.storage.key 一致")
    for group_name, group in (("persistent", persistent), ("ephemeral", ephemeral)):
        for key, entry in group.items():
            path = f"stateKeys.{group_name}.{key}"
            if not isinstance(entry, dict):
                err(path, "必须为对象")
                continue
            check_node_anchors(entry, path)

    # 视图 ID 与视图定义
    expected = set(EXPECTED_VIEWS)
    view_ids = id_policy.get("viewIds")
    listed_views = set()
    if not isinstance(view_ids, list) or not view_ids:
        err("idPolicy.viewIds", "必须为非空列表")
        view_ids = []
    for i, vid in enumerate(view_ids):
        path = f"idPolicy.viewIds[{i}]"
        if not check_text(vid, path):
            continue
        if vid in listed_views:
            err(path, f"重复视图 ID {vid}")
        listed_views.add(vid)
    if listed_views != expected:
        err(
            "idPolicy.viewIds",
            f"必须恰好包含 8 个固定视图 ID；缺少={sorted(expected - listed_views)} 多余={sorted(listed_views - expected)}",
        )
    if set(views) != expected:
        err(
            "views",
            f"键必须恰好为固定视图 ID；缺少={sorted(expected - set(views))} 多余={sorted(set(views) - expected)}",
        )
    hash_routes = id_policy.get("hashRoutes")
    if isinstance(hash_routes, dict) and set(hash_routes) != set(views):
        err("idPolicy.hashRoutes", "键必须与 views 的视图 ID 一致")

    for vid, view in views.items():
        if not isinstance(view, dict):
            err(f"views.{vid}", "必须为对象")
            continue
        state_refs = view.get("state")
        if not isinstance(state_refs, list):
            err(f"views.{vid}.state", "必须为列表")
        else:
            for i, ref in enumerate(state_refs):
                path = f"views.{vid}.state[{i}]"
                if not check_text(ref, path):
                    continue
                if ref.startswith("state."):
                    if ref[6:] not in persistent:
                        err(path, f"未知持久化状态键 {ref}")
                elif ref.split(".", 1)[0] not in ephemeral:
                    err(path, f"未知临时状态键 {ref}")
        parent = view.get("parent")
        if parent is not None and (not isinstance(parent, str) or parent not in views):
            err(f"views.{vid}.parent", f"未知视图 {parent!r}")
        for field in ("entry", "functions"):
            check_str_list(view.get(field), f"views.{vid}.{field}")
        check_node_anchors(view, f"views.{vid}")

    entry_functions = bindings.get("entryFunctions")
    if not isinstance(entry_functions, dict):
        err("bindings.entryFunctions", "必须为对象")
    else:
        if set(entry_functions) != set(views):
            err("bindings.entryFunctions", "键必须与 views 的视图 ID 一致")
        for vid, value in entry_functions.items():
            check_text(value, f"bindings.entryFunctions.{vid}")

    # 流程与转移
    flow_ids = set()
    transition_ids = set()
    for fi, flow in enumerate(flows):
        flow_path = f"flows[{fi}]"
        if not isinstance(flow, dict):
            err(flow_path, "必须为对象")
            continue
        fid = flow.get("id")
        if check_text(fid, f"{flow_path}.id"):
            flow_path = f"flows[{fid}]"
            if fid in flow_ids:
                err(f"{flow_path}.id", f"重复流程 ID {fid}")
            flow_ids.add(fid)
        for field in ("title", "goal"):
            check_text(flow.get(field), f"{flow_path}.{field}")
        transitions = flow.get("transitions")
        if not isinstance(transitions, list) or not transitions:
            err(f"{flow_path}.transitions", "必须为非空列表")
            continue
        for ti, transition in enumerate(transitions):
            trans_path = f"{flow_path}.transitions[{ti}]"
            if not isinstance(transition, dict):
                err(trans_path, "必须为对象")
                continue
            tid = transition.get("id")
            if check_text(tid, f"{trans_path}.id"):
                trans_path = f"{flow_path}.transitions[{tid}]"
                if tid in transition_ids:
                    err(f"{trans_path}.id", f"全局重复转移 ID {tid}")
                transition_ids.add(tid)
            for side in ("from", "to"):
                target = transition.get(side)
                if not isinstance(target, str) or target not in views:
                    err(f"{trans_path}.{side}", f"未知视图 {target!r}")
            for field in ("action", "precondition", "expect", "stateWrite", "recovery"):
                check_text(transition.get(field), f"{trans_path}.{field}")
            check_node_anchors(transition, trans_path)

    # 用例与引用
    case_ids = set()
    declared_fixture_set = set(fixture_paths)
    for ci, case in enumerate(cases):
        case_path = f"cases[{ci}]"
        if not isinstance(case, dict):
            err(case_path, "必须为对象")
            continue
        cid = case.get("id")
        if check_text(cid, f"{case_path}.id"):
            case_path = f"cases[{cid}]"
            if cid in case_ids:
                err(f"{case_path}.id", f"重复用例 ID {cid}")
            case_ids.add(cid)
        for field in ("title", "precondition", "recovery", "boundary"):
            check_text(case.get(field), f"{case_path}.{field}")
        for field in ("steps", "expect"):
            check_str_list(case.get(field), f"{case_path}.{field}")

        def check_refs(field, targets, label):
            values = case.get(field)
            if not isinstance(values, list) or not values:
                err(f"{case_path}.{field}", "必须为非空列表")
                return
            seen = set()
            for i, value in enumerate(values):
                path = f"{case_path}.{field}[{i}]"
                if not check_text(value, path):
                    continue
                if value in seen:
                    err(path, f"重复引用 {value}")
                seen.add(value)
                if value not in targets:
                    err(path, f"未知{label} {value}")

        check_refs("views", views, "视图")
        check_refs("flows", flow_ids, "流程")
        check_refs("transitions", transition_ids, "转移")

        fixtures_ref = case.get("fixtures")
        if fixtures_ref is not None:
            if not isinstance(fixtures_ref, list):
                err(f"{case_path}.fixtures", "必须为 null 或列表")
            else:
                for i, raw in enumerate(fixtures_ref):
                    path = f"{case_path}.fixtures[{i}]"
                    if not check_text(raw, path):
                        continue
                    if raw.strip() not in declared_fixture_set:
                        err(path, f"未在 boundary.fixtures 声明: {raw.strip()}")
        check_node_anchors(case, case_path)

    stats.update(
        views=len(views),
        flows=len(flow_ids),
        transitions=len(transition_ids),
        cases=len(case_ids),
        fixtures=len(fixture_paths),
        anchors=anchor_count,
        anchorsPassed=anchors_passed,
        anchorsFailed=anchors_failed,
        sourceAnchors=source_count,
        sourcePassed=source_passed,
        sourceFailed=source_failed,
        rewrittenAnchors=rewritten_count,
        runtime=runtime_count,
        removedAnchors=removed_count,
        runtimeEntries=runtime_entries,
    )
    return errors, stats


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    for stream in (sys.stdout, sys.stderr):
        if hasattr(stream, "reconfigure"):
            stream.reconfigure(encoding="utf-8", errors="replace")

    if any(arg in ("-h", "--help") for arg in argv):
        print("用法: python validate_flows.py [--list-runtime] [flows.json]")
        return 0
    flags = [arg for arg in argv if arg.startswith("-")]
    positional = [arg for arg in argv if not arg.startswith("-")]
    unknown_flags = [arg for arg in flags if arg != "--list-runtime"]
    if unknown_flags:
        print(
            f"错误: 未知选项 {unknown_flags[0]}。用法: python validate_flows.py [--list-runtime] [flows.json]",
            file=sys.stderr,
        )
        return 2
    if len(positional) > 1:
        print(
            "错误: 参数过多。用法: python validate_flows.py [--list-runtime] [flows.json]",
            file=sys.stderr,
        )
        return 2
    list_runtime = "--list-runtime" in flags

    script_dir = Path(__file__).resolve().parent
    flows_path = (Path(positional[0]).expanduser() if positional else script_dir / "flows.json").resolve()
    try:
        data, duplicate_keys = _load_json(flows_path)
    except ValueError as exc:
        print(f"错误: {exc}", file=sys.stderr)
        return 2

    errors, stats = validate(data, flows_path.parent, duplicate_keys)
    anchor_summary = (
        f"anchors={stats['anchors']} 真实DOM通过={stats['anchorsPassed']} "
        f"失败={stats['anchorsFailed']} | "
        f"源码定位={stats['sourceAnchors']}（含改写={stats['rewrittenAnchors']}）"
        f"通过={stats['sourcePassed']} 失败={stats['sourceFailed']} | "
        f"动态待浏览器验证={stats['runtime']} | 已删除记录={stats['removedAnchors']} | "
        f"合计={stats['anchors'] + stats['sourceAnchors'] + stats['runtime'] + stats['removedAnchors']}"
    )
    if errors:
        print(f"静态检查失败（不是 UI 验收）: {flows_path}", file=sys.stderr)
        for item in errors:
            print(f"- {item}", file=sys.stderr)
        print(f"共 {len(errors)} 项问题", file=sys.stderr)
        print(anchor_summary, file=sys.stderr)
        return 1

    print(f"静态检查通过（仅结构与真实 DOM 锚点匹配，不是 UI/交互验收）: {flows_path}")
    print(
        f"views={stats['views']} flows={stats['flows']} transitions={stats['transitions']} "
        f"cases={stats['cases']} fixtures={stats['fixtures']} {anchor_summary}"
    )
    if stats["runtime"]:
        print(
            f"待浏览器验证动态断言 {stats['runtime']} 条（runtime 字段，静态不判通过/失败；"
            "加 --list-runtime 查看清单）"
        )
    if list_runtime:
        for path, anchor, action in stats["runtimeEntries"]:
            print(f"  - {path} :: {action}  [锚点 {anchor}]")
    return 0


if __name__ == "__main__":
    sys.exit(main())
