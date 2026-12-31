#!/usr/bin/env python3
"""Validate, package and index a personal OpenManager plugins/themes repository.

Matches OpenManager's actual runtime checks (OmPackageSecurity.kt), including
all 5 permissions, all 4 runners, `tool` packages (linux/system/android), and
`.omtheme` packages. Auto-detects the GitHub repository from GITHUB_REPOSITORY
or `git remote get-url origin`.
"""
import argparse
import hashlib
import io
import json
import os
import re
import subprocess
import sys
import zipfile
from pathlib import Path
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parent.parent
DIST = ROOT / "dist"
REGISTRY = ROOT / "registry.json"

SCHEMA_VERSION = 1
ZIP_TIMESTAMP = (1980, 1, 1, 0, 0, 0)
PLUGIN_MAX_ENTRIES = 64
PLUGIN_MAX_BYTES = 8 * 1024 * 1024
THEME_MAX_ENTRIES = 128
THEME_MAX_BYTES = 8 * 1024 * 1024
MAX_ENTRY_NAME = 200

ID_RE = re.compile(r"^[a-z0-9._-]{3,80}$")
ACTION_ID_RE = re.compile(r"^[A-Za-z0-9._-]{1,80}$")
VERSION_RE = re.compile(r"^[0-9A-Za-z.+_-]{1,40}$")
EXT_RE = re.compile(r"^(?:[a-z0-9_+-]{1,16}|\*)$")
ICON_NAME_RE = re.compile(r"^[a-z0-9_-]{0,40}$")
ICON_SLOT_RE = re.compile(r"^[a-z0-9_]{1,40}$")
SETTING_KEY_RE = re.compile(r"^[a-z0-9_]{1,40}$")
CMD_NAME_RE = re.compile(r"^[a-z0-9][a-z0-9._-]{0,39}$")
FOLDER_RE = re.compile(r"^[a-z0-9][a-z0-9-]{0,39}$")
ALPINE_PKG_RE = re.compile(r"^[a-z0-9][a-z0-9._+-]{0,63}$")
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
ENV_NAME_RE = re.compile(r"^[A-Z][A-Z0-9_]{0,63}$")
COLOR_RE = re.compile(r"^#(?:[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$")
LANG_RE = re.compile(r"^[A-Za-z]{2,3}(?:-[A-Za-z0-9]{2,8})?$")
SLUG_RE = re.compile(r"^[a-z0-9][a-z0-9._-]*$")
PLACEHOLDER_RE = re.compile(r"\{(path|dir|name|stem|ext|(?:setting|input)\.[a-z0-9_]{1,40})\}")
URL_PLACEHOLDER_RE = re.compile(r"\{[a-z]{1,20}\}")
GH_REMOTE_RE = re.compile(r"(?:github\.com[:/])([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+?)(?:\.git)?/?$")

PERMISSIONS = {"terminal.exec", "file.read", "editor.selection", "network.https", "clipboard.write"}
ACTION_TYPES = {"file_action", "editor_selection", "folder_action"}
RUNNERS = {"terminal_command", "http_translate", "copy_transformed", "open_url"}
TRANSFORMS = {"uppercase", "lowercase", "trim", "base64_encode", "base64_decode", "url_encode", "url_decode", "sha256"}
SETTING_TYPES = {"string", "bool", "select", "int", "folder"}
INPUT_TYPES = {"string", "bool", "select", "int", "link", "file"}
THEME_MODES = {"dark", "light", "amoled", "any"}
RESERVED_CMDS = {"om-linux", "om-box", "om-py", "xdg-open", "termux-open-url", "sh", "su"}
COLOR_TOKENS = {
    "accent", "toolbarBg", "appBarBg", "activePanelBg", "inactivePanelBg", "paneDivider",
    "bottomBarBg", "drawerBg", "drawerHeaderBg", "drawerCircleBg", "dialogBg", "cardBg",
    "screenBg", "textPrimary", "filePrimaryText", "textSecondary", "iconTint",
    "drawerIconTint", "dividerLineColor",
}
LOCAL_SUFFIXES = {"localhost", "local", "localdomain", "internal", "intranet", "lan", "home", "corp", "private"}


def check(cond, msg):
    if not cond:
        raise ValueError(msg)


def is_safe_relative_path(path: str) -> bool:
    return (
        1 <= len(path) <= MAX_ENTRY_NAME
        and not any(c in ("\\", ":") or ord(c) < 32 or ord(c) == 127 for c in path)
        and all(part not in ("", ".", "..") for part in path.split("/"))
    )


def is_safe_https_url(url: str) -> bool:
    if len(url) > 8000 or any(ord(c) <= 32 or ord(c) > 126 or c == "\\" for c in url):
        return False
    parts = urlsplit(url)
    if parts.scheme.lower() != "https" or not parts.hostname or "@" in (parts.netloc or ""):
        return False
    labels = parts.hostname.lower().rstrip(".").split(".")
    if len(labels) < 2 or any(not lb for lb in labels):
        return False
    if labels[-1] in LOCAL_SUFFIXES or parts.hostname.lower().endswith(".home.arpa"):
        return False
    return True


def is_png_or_webp(data: bytes) -> bool:
    return (len(data) > 8 and data[:6] == b"\x89PNG\r\n") or (len(data) >= 12 and data[:4] == b"RIFF" and data[8:12] == b"WEBP")


def check_text(field: str, value, max_len: int, required: bool = False):
    check(isinstance(value, str), f"{field} must be a string")
    if required:
        check(bool(value.strip()), f"{field} cannot be empty")
    check(len(value) <= max_len, f"{field} too long ({len(value)} > {max_len})")
    for ch in value:
        code = ord(ch)
        is_ctrl = (code < 32 and not (field == "description" and ch == "\n")) or code == 127
        is_bidi = (0x202A <= code <= 0x202E) or (0x2066 <= code <= 0x2069)
        check(not is_ctrl and not is_bidi, f"{field} has forbidden control/bidi char")


def validate_command_template(tpl: str):
    check(isinstance(tpl, str) and 1 <= len(tpl) <= 2000, "commandTemplate length must be 1..2000")
    check(all(ord(c) >= 32 and ord(c) != 127 for c in tpl), "commandTemplate has control chars")
    for bad in ("$'", "((", "<<"):
        check(bad not in tpl, f"commandTemplate cannot contain {bad}")
    placeholders = {m.start() for m in PLACEHOLDER_RE.finditer(tpl)}
    quote = None
    i = 0
    while i < len(tpl):
        c = tpl[i]
        if i in placeholders and quote is not None:
            raise ValueError("placeholder inside quotes (auto-quoted by OpenManager)")
        if c == "\\" and quote != "'":
            check((i + 1) not in placeholders, "escaped placeholder")
            i += 2
            continue
        if quote is not None:
            if c == quote:
                quote = None
        elif c in ("'", '"', "`"):
            quote = c
        i += 1
    check(quote is None, "unclosed quote in commandTemplate")


def validate_cwd(cwd: str):
    rest = cwd[5:] if cwd.startswith("{dir}") else cwd
    check(
        (rest.startswith("/") or (rest == "" and cwd != ""))
        and len(cwd) <= 500
        and "{" not in rest
        and all(ord(c) >= 32 and ord(c) != 127 for c in cwd)
        and ".." not in rest.split("/"),
        f"invalid cwd: {cwd}",
    )


def validate_common(m: dict, fmt: str):
    check(m.get("format") == fmt, f"format must be {fmt!r}")
    check(type(m.get("schemaVersion")) is int and m["schemaVersion"] == SCHEMA_VERSION, f"schemaVersion must be {SCHEMA_VERSION}")
    pid = m.get("id", "")
    check(isinstance(pid, str) and ID_RE.match(pid) and not pid.startswith(".") and not pid.endswith(".") and ".." not in pid, f"invalid id: {pid!r}")
    check_text("name", m.get("name"), 80, required=True)
    check(isinstance(m.get("version"), str) and VERSION_RE.match(m["version"]), f"invalid version: {m.get('version')!r}")
    check_text("author", m.get("author", ""), 80)
    check_text("description", m.get("description", ""), 2000)


def validate_settings(settings: list, allowed_types: set, has_tool: bool, label: str):
    check(len(settings) <= 24, f"{label}: max 24 entries")
    seen = set()
    for s in settings:
        key = s.get("key", "")
        check(SETTING_KEY_RE.match(key) and key not in seen, f"{label}: invalid/duplicate key {key!r}")
        seen.add(key)
        check(s.get("type") in allowed_types, f"{label}.{key}: invalid type {s.get('type')!r}")
        check_text("title", s.get("title"), 80, required=True)
        check_text("description", s.get("description", ""), 300)
        if s.get("optionsCommand"):
            oc = s["optionsCommand"]
            check(has_tool and isinstance(oc, str) and len(oc) <= 500 and all(ord(c) >= 32 and ord(c) != 127 for c in oc), f"{label}.{key}: invalid optionsCommand")
        if s["type"] == "select":
            check(bool(s.get("options")), f"{label}.{key}: select requires options")


def validate_plugin(folder: Path, m: dict) -> dict:
    validate_common(m, "omplugin")
    perms = m.get("permissions", [])
    check(set(perms).issubset(PERMISSIONS), f"unknown permissions: {set(perms) - PERMISSIONS}")
    perm_set = set(perms)

    tool = m.get("tool")
    is_locked = bool(tool and tool.get("ui") in ("proxy_check", "voices"))
    actions = m.get("actions", [])
    if is_locked:
        check(len(actions) == 0, "locked ui tool must have 0 actions")
    elif tool and tool.get("ui"):
        check(0 <= len(actions) <= 32, "invalid action count")
    else:
        check(1 <= len(actions) <= 32, "plugin needs 1..32 actions")

    seen_a = set()
    for a in actions:
        aid = a.get("id", "")
        check(ACTION_ID_RE.match(aid) and aid not in seen_a, f"invalid/duplicate action id: {aid!r}")
        seen_a.add(aid)
        atype = a.get("type")
        check(atype in ACTION_TYPES, f"{aid}: invalid action type {atype!r}")
        check_text("title", a.get("title"), 80, required=True)
        check(ICON_NAME_RE.match(a.get("icon", "")), f"{aid}: invalid icon name")
        exts = a.get("extensions", [])
        check(len(exts) <= 128 and all(EXT_RE.match(e) for e in exts), f"{aid}: invalid extensions")

        r = a.get("runner", {})
        rk = r.get("kind")
        check(rk in RUNNERS, f"{aid}: unknown runner {rk!r}")
        req = set()
        if atype == "editor_selection":
            req.add("editor.selection")
        if rk == "terminal_command":
            check(atype != "editor_selection", f"{aid}: terminal_command not valid in editor_selection")
            validate_command_template(r.get("commandTemplate", ""))
            if r.get("cwd") is not None:
                validate_cwd(r["cwd"])
            req.add("terminal.exec")
        elif rk == "http_translate":
            check(atype == "editor_selection", f"{aid}: http_translate only valid in editor_selection")
            check(is_safe_https_url(r.get("endpoint", "")), f"{aid}: unsafe endpoint")
            if r.get("defaultTargetLang") is not None:
                check(LANG_RE.match(r["defaultTargetLang"]), f"{aid}: invalid defaultTargetLang")
            req.add("network.https")
        elif rk == "copy_transformed":
            check(r.get("transform") in TRANSFORMS, f"{aid}: unknown transform")
            req.add("clipboard.write")
            if atype == "file_action":
                req.add("file.read")
        elif rk == "open_url":
            tpl = r.get("urlTemplate", "")
            authority = tpl.split("://", 1)[-1].split("/", 1)[0].split("?", 1)[0].split("#", 1)[0]
            check("{" not in authority and is_safe_https_url(URL_PLACEHOLDER_RE.sub("x", tpl)), f"{aid}: unsafe urlTemplate")
            req.add("network.https")
        if atype == "folder_action":
            check(rk == "terminal_command", f"{aid}: folder_action requires terminal_command")
        missing = req - perm_set
        check(not missing, f"{aid}: missing required permissions: {sorted(missing)}")

        inputs = a.get("inputs", [])
        if inputs:
            check(rk == "terminal_command", f"{aid}: inputs only allowed on terminal_command")
            validate_settings(inputs, INPUT_TYPES, tool is not None, f"action.{aid}.inputs")

    settings = m.get("settings", [])
    validate_settings(settings, SETTING_TYPES, tool is not None, "settings")

    if tool:
        rt = tool.get("runtime")
        check(rt in ("linux", "system", "android"), f"invalid tool.runtime: {rt!r}")
        cmds = tool.get("commands", {})
        check(1 <= len(cmds) <= 16, "tool.commands must have 1..16 entries")
        for cname, prog in cmds.items():
            check(CMD_NAME_RE.match(cname) and cname not in RESERVED_CMDS, f"disallowed command: {cname!r}")
            if rt == "android":
                check(CMD_NAME_RE.match(prog), f"invalid android program: {prog!r}")
            else:
                check(prog.startswith("/") and is_safe_relative_path(prog[1:]), f"invalid program path: {prog!r}")
        abis = tool.get("abis", [])
        check(1 <= len(abis) <= 8, "tool.abis must have 1..8 entries")
        for pkg in tool.get("packages", []):
            check(ALPINE_PKG_RE.match(pkg), f"invalid alpine package: {pkg!r}")
        for fpath in tool.get("files", []):
            check(fpath.startswith("/root/") and is_safe_relative_path(fpath[len("/root/"):]), f"tool.files must be under /root/: {fpath!r}")
        install = tool.get("install", "")
        if rt in ("linux", "system"):
            check(isinstance(install, str) and 0 < len(install.strip()) and len(install) <= 16000, f"invalid tool.install length: {len(install)}")
            check(all((ord(c) >= 32 and ord(c) != 127) or c == "\n" for c in install), "control char in tool.install")
        if rt == "system":
            check(FOLDER_RE.match(tool.get("folder", "")), "invalid tool.folder")
            imgs = tool.get("images", {})
            check(set(imgs.keys()) == set(abis), "tool.images keys must match tool.abis")
            for abi, img in imgs.items():
                check(is_safe_https_url(img.get("url", "")) and SHA256_RE.match(img.get("sha256", "")), f"invalid image for {abi}")
            check(not tool.get("packages") and not tool.get("files"), "system tool cannot have packages or files")
            check(
                any(s["key"] == "all_storage" and s["type"] == "bool" and str(s.get("defaultValue", "")).lower() != "true" for s in settings),
                "system tool requires bool setting 'all_storage' with defaultValue 'false'",
            )
            check({"terminal.exec", "network.https"}.issubset(perm_set), "system tool requires terminal.exec and network.https")
        elif rt == "android":
            check(is_safe_https_url(tool.get("release", "").replace("{abi}", "abi")), "invalid tool.release URL")
            needed = {"network.https"} if is_locked else {"terminal.exec", "network.https"}
            check(needed.issubset(perm_set), f"android tool missing permissions: {needed - perm_set}")
        else:
            check({"terminal.exec", "network.https"}.issubset(perm_set), "linux tool requires terminal.exec and network.https")
        ver = tool.get("version", "")
        check(len(ver) <= 200 and all(ord(c) >= 32 and ord(c) != 127 for c in ver), "invalid tool.version")
        for ek, ev in tool.get("env", {}).items():
            check(ENV_NAME_RE.match(ek) and not ek.startswith("LD_") and isinstance(ev, str) and len(ev) <= 500, f"disallowed env: {ek!r}")

    shots = m.get("screenshots", [])
    check(len(shots) <= 8 and all(is_safe_https_url(u) for u in shots), "invalid screenshots")

    translations = m.get("translations", {})
    check(len(translations) <= 40, "max 40 languages in translations")
    for lang, texts in translations.items():
        check(len(texts) <= 200, f"translations.{lang}: max 200 keys")
        for tk, tv in texts.items():
            check_text("description" if tk == "description" else "title", tv, 2000 if tk == "description" else (300 if tk.endswith(".description") else 80))

    assets = {"manifest.json": folder / "manifest.json"}
    icon_rel = m.get("icon", "")
    if icon_rel:
        check(is_safe_relative_path(icon_rel), f"unsafe icon path: {icon_rel!r}")
        icon_file = folder / icon_rel
        check(icon_file.is_file() and is_png_or_webp(icon_file.read_bytes()), f"missing or invalid icon: {icon_rel!r}")
        assets[icon_rel] = icon_file
    elif (folder / "icon.png").is_file():
        check(is_png_or_webp((folder / "icon.png").read_bytes()), "invalid icon.png")
        assets["icon.png"] = folder / "icon.png"

    total = sum(p.stat().st_size for p in assets.values())
    check(len(assets) <= PLUGIN_MAX_ENTRIES and total <= PLUGIN_MAX_BYTES, "plugin package exceeds size/entry limits")
    return assets


def validate_theme(folder: Path, m: dict) -> dict:
    validate_common(m, "omtheme")
    check(m.get("mode") in THEME_MODES, f"invalid theme mode: {m.get('mode')!r}")
    for token, color in m.get("colors", {}).items():
        check(token in COLOR_TOKENS and isinstance(color, str) and COLOR_RE.match(color), f"invalid color {token}: {color!r}")
    assets = {"manifest.json": folder / "manifest.json"}
    for slot, rel in m.get("icons", {}).items():
        check(ICON_SLOT_RE.match(slot) and is_safe_relative_path(rel), f"invalid icon slot/path: {slot}: {rel}")
        check(rel.lower().endswith((".png", ".webp")), f"icon {slot} must be .png or .webp")
        icon_path = folder / rel
        check(icon_path.is_file() and is_png_or_webp(icon_path.read_bytes()), f"missing/invalid icon {rel}")
        assets[rel] = icon_path
    total = sum(p.stat().st_size for p in assets.values())
    check(len(assets) <= THEME_MAX_ENTRIES and total <= THEME_MAX_BYTES, "theme package exceeds size/entry limits")
    return assets


def build_zip(assets: dict) -> bytes:
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_STORED) as zf:
        for name in sorted(assets):
            info = zipfile.ZipInfo(name, ZIP_TIMESTAMP)
            info.create_system = 3
            info.external_attr = 0o100644 << 16
            zf.writestr(info, assets[name].read_bytes())
    return buf.getvalue()


def detect_repo() -> str:
    env_repo = os.environ.get("GITHUB_REPOSITORY", "").strip()
    if env_repo and "/" in env_repo:
        return env_repo
    try:
        out = subprocess.check_output(
            ["git", "remote", "get-url", "origin"], cwd=ROOT, text=True, stderr=subprocess.DEVNULL
        ).strip()
        m = GH_REMOTE_RE.search(out)
        if m:
            return f"{m.group(1)}/{m.group(2)}"
    except Exception:
        pass
    return "OWNER/REPO"


def detect_branch() -> str:
    return os.environ.get("GITHUB_REF_NAME", "").strip() or "main"


def build_all(repo: str, branch: str, repo_name: str, repo_desc: str):
    raw_base = f"https://raw.githubusercontent.com/{repo}/{branch}/"
    dist_base = raw_base + "dist/"
    registry = {
        "schemaVersion": SCHEMA_VERSION,
        "name": repo_name,
        "description": repo_desc,
        "homepage": f"https://github.com/{repo}",
        "items": [],
        "tools": [],
    }
    packages = {}
    seen_ids = set()
    errors = []

    kinds = [
        ("plugins", "omplugin", ".omplugin", validate_plugin),
        ("themes", "omtheme", ".omtheme", validate_theme),
    ]
    for dirname, fmt, suffix, validator in kinds:
        base_dir = ROOT / dirname
        if not base_dir.is_dir():
            continue
        for mp in sorted(base_dir.glob("*/manifest.json")):
            folder = mp.parent
            try:
                check(SLUG_RE.match(folder.name), f"invalid folder slug: {folder.name}")
                m = json.loads(mp.read_text(encoding="utf-8"))
                assets = validator(folder, m)
                key = f"{fmt}/{m['id']}"
                check(key not in seen_ids, f"duplicate extension: {key}")
                seen_ids.add(key)
                data = build_zip(assets)
            except Exception as exc:
                errors.append(f"{dirname}/{folder.name}: {exc}")
                continue
            fname = f"{folder.name}-{m['version']}{suffix}"
            packages[fname] = data
            entry = {
                "format": fmt,
                "id": m["id"],
                "name": m["name"],
                "version": m["version"],
                "author": m.get("author", ""),
                "description": m.get("description", ""),
                "downloadUrl": dist_base + fname,
                "sha256": hashlib.sha256(data).hexdigest(),
                "sizeBytes": len(data),
                "permissions": m.get("permissions", []) if fmt == "omplugin" else [],
                "tags": ["theme", m["mode"]] if fmt == "omtheme" else ["plugin", folder.name],
            }
            if m.get("category"):
                entry["category"] = m["category"]
            elif fmt == "omtheme":
                entry["category"] = "Themes"
            icon_rel = m.get("icon", "icon.png") if fmt == "omplugin" else "icon.png"
            if (folder / icon_rel).is_file():
                digest = hashlib.sha256((folder / icon_rel).read_bytes()).hexdigest()[:8]
                entry["iconUrl"] = f"{raw_base}{dirname}/{folder.name}/{icon_rel}?v={digest}"
            if m.get("screenshots"):
                entry["screenshots"] = m["screenshots"]
            if m.get("settings"):
                entry["settings"] = m["settings"]
            if m.get("translations"):
                desc_tr = {lang: {"description": t["description"]} for lang, t in m["translations"].items() if "description" in t}
                if desc_tr:
                    entry["translations"] = desc_tr
            if m.get("credit"):
                entry["credit"] = m["credit"]
            if m.get("minVersionCode"):
                entry["minVersionCode"] = m["minVersionCode"]
            if m.get("tool"):
                entry["abis"] = m["tool"]["abis"]
                entry["runtime"] = m["tool"]["runtime"]
            target = "tools" if m.get("tool") else "items"
            registry[target].append(entry)

    if errors:
        raise SystemExit("\n".join(errors))
    return packages, registry


def main():
    parser = argparse.ArgumentParser(description="Validate, package and index OpenManager plugins and themes.")
    parser.add_argument("--repo", default=None, help="GitHub owner/repo (auto-detected from git remote or GITHUB_REPOSITORY)")
    parser.add_argument("--branch", default=None, help="Branch name (default: GITHUB_REF_NAME or main)")
    parser.add_argument("--name", default="Personal OpenManager Plugins", help="Repository display name in OpenManager")
    parser.add_argument("--description", default="Personal plugins (.omplugin) and themes (.omtheme) for OpenManager", help="Repository description")
    parser.add_argument("--check", action="store_true", help="Verify dist/ and registry.json are up to date without writing")
    args = parser.parse_args()

    repo = args.repo or detect_repo()
    branch = args.branch or detect_branch()
    packages, registry = build_all(repo, branch, args.name, args.description)
    outputs = {DIST / name: data for name, data in packages.items()}
    outputs[REGISTRY] = (json.dumps(registry, indent=2, ensure_ascii=False) + "\n").encode("utf-8")

    if args.check:
        stale = [
            p.relative_to(ROOT).as_posix()
            for p, data in outputs.items()
            if not p.is_file() or p.read_bytes() != data
        ]
        if stale:
            print("Out of date: " + ", ".join(stale), file=sys.stderr)
            return 1
    else:
        DIST.mkdir(exist_ok=True)
        for path, data in outputs.items():
            path.write_bytes(data)

    for entry in registry["items"] + registry["tools"]:
        fname = entry["downloadUrl"].rsplit("/", 1)[1]
        print(f"OK {entry['sha256']}  {entry['sizeBytes']:>6}  {fname}")
    print(f"Repo: {repo}@{branch} ({len(registry['items'])} items, {len(registry['tools'])} tools)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
