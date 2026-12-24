#!/usr/bin/env python3
"""modu-ui-handoff/flows.json 静态校验（仅 Python 3 标准库）。

用法:
  python validate_flows.py [flows.json]

不传路径时读取脚本同目录的 flows.json，可在任意工作目录执行。
prototype 与 fixtures 路径均相对 flows.json 所在目录解析。

校验内容:
  - JSON 合法性、重复键、顶层字段
  - 固定 8 个视图 ID、ID 唯一、视图/流程/转移/用例/状态键引用
  - prototype 与 fixtures 文件存在且可读取，fixture 为合法 JSON
  - 所有 anchors / anchor 字面串都存在于原型 HTML 中

锚点是 HTML 原文的精确子串（id、函数名、data-* 片段、文案等），
只做字符串包含检查，不当作 CSS/JS 执行。本脚本不是 UI 或交互验收。

退出码: 0 通过；1 校验失败；2 读取或解析失败。
"""
from __future__ import annotations

import json
import re
import sys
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
    stats = {"views": 0, "flows": 0, "transitions": 0, "cases": 0, "fixtures": 0, "anchors": 0}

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

    # 原型路径与 HTML 读取
    prototype = bindings.get("prototype")
    proto_label = prototype if isinstance(prototype, str) else repr(prototype)
    if "prototype" not in boundary:
        err("boundary.prototype", "缺少字段")
    elif boundary.get("prototype") != prototype:
        err("boundary.prototype", "必须与 bindings.prototype 一致")
    html = None
    proto_path = resolve_relative(prototype, "bindings.prototype")
    if proto_path is not None:
        try:
            if not proto_path.is_file():
                err("bindings.prototype", f"文件不存在: {prototype}")
            else:
                html = proto_path.read_text(encoding="utf-8")
                if not html.strip():
                    err("bindings.prototype", f"文件为空: {prototype}")
                else:
                    # 原型拆分为多文件：按页面加载顺序合并 css/*.css 与 js/*.js 文本后再做锚点断言
                    proto_root = proto_path.parent.resolve()
                    for ref in re.findall(r'(?:href|src)="([^"\s]+\.(?:css|js))"', html):
                        if "://" in ref or ref.startswith("//"):
                            continue
                        target = (proto_root / ref).resolve()
                        if proto_root not in target.parents:
                            err("bindings.prototype", f"引用路径越出原型目录: {ref}")
                            continue
                        if not target.is_file():
                            err("bindings.prototype", f"引用的本地资源不存在: {ref}")
                            continue
                        try:
                            html += "\n" + target.read_text(encoding="utf-8")
                        except (OSError, UnicodeDecodeError) as exc:
                            err("bindings.prototype", f"无法读取 {ref}: {exc}")
        except (OSError, UnicodeDecodeError) as exc:
            err("bindings.prototype", f"无法读取 {prototype}: {exc}")

    # 锚点检查
    anchor_count = 0

    def check_anchor(anchor, path):
        nonlocal anchor_count
        if not _is_text(anchor) or len(anchor.strip()) < MIN_ANCHOR_LEN:
            err(path, f"锚点必须为至少 {MIN_ANCHOR_LEN} 个字符的非空字符串")
            return
        value = anchor.strip()
        anchor_count += 1
        if html is not None and value not in html:
            err(path, f"锚点在 {proto_label} 中未找到: {value!r}")

    def check_anchor_list(anchors, path):
        if not isinstance(anchors, list) or not anchors:
            err(path, "anchors 必须为非空字符串列表")
            return
        for i, anchor in enumerate(anchors):
            check_anchor(anchor, f"{path}[{i}]")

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
    check_anchor(storage.get("anchor"), "stateKeys.storage.anchor")
    if _is_text(storage.get("key")) and bindings.get("storageKey") != storage.get("key"):
        err("bindings.storageKey", "必须与 stateKeys.storage.key 一致")
    for group_name, group in (("persistent", persistent), ("ephemeral", ephemeral)):
        for key, entry in group.items():
            path = f"stateKeys.{group_name}.{key}"
            if not isinstance(entry, dict):
                err(path, "必须为对象")
                continue
            check_anchor_list(entry.get("anchors"), f"{path}.anchors")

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
        check_anchor_list(view.get("anchors"), f"views.{vid}.anchors")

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
            check_anchor_list(transition.get("anchors"), f"{trans_path}.anchors")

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
        check_anchor_list(case.get("anchors"), f"{case_path}.anchors")

    stats.update(
        views=len(views),
        flows=len(flow_ids),
        transitions=len(transition_ids),
        cases=len(case_ids),
        fixtures=len(fixture_paths),
        anchors=anchor_count,
    )
    return errors, stats


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    for stream in (sys.stdout, sys.stderr):
        if hasattr(stream, "reconfigure"):
            stream.reconfigure(encoding="utf-8", errors="replace")

    if any(arg in ("-h", "--help") for arg in argv):
        print("用法: python validate_flows.py [flows.json]")
        return 0
    if len(argv) > 1:
        print("错误: 参数过多。用法: python validate_flows.py [flows.json]", file=sys.stderr)
        return 2

    script_dir = Path(__file__).resolve().parent
    flows_path = (Path(argv[0]).expanduser() if argv else script_dir / "flows.json").resolve()
    try:
        data, duplicate_keys = _load_json(flows_path)
    except ValueError as exc:
        print(f"错误: {exc}", file=sys.stderr)
        return 2

    errors, stats = validate(data, flows_path.parent, duplicate_keys)
    if errors:
        print(f"静态检查失败（不是 UI 验收）: {flows_path}", file=sys.stderr)
        for item in errors:
            print(f"- {item}", file=sys.stderr)
        print(f"共 {len(errors)} 项问题", file=sys.stderr)
        return 1

    print(f"静态检查通过（仅结构与锚点字面匹配，不是 UI/交互验收）: {flows_path}")
    print(
        f"views={stats['views']} flows={stats['flows']} transitions={stats['transitions']} "
        f"cases={stats['cases']} fixtures={stats['fixtures']} anchors={stats['anchors']}"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
