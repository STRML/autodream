#!/usr/bin/env python3
import json
import os
import sqlite3
import sys
import urllib.parse
from pathlib import Path


def extract_conv_and_brain(session_path):
    p = Path(os.path.abspath(session_path))
    parts = p.parts
    if ".system_generated" in parts:
        idx = parts.index(".system_generated")
        if idx >= 1:
            conv_id = parts[idx - 1]
            brain_dir = Path(*parts[:idx - 1]) if idx > 1 else None
            return conv_id, brain_dir
    if len(parts) >= 2:
        conv_id = p.parent.name
        brain_dir = p.parent.parent if len(parts) >= 3 else None
        return conv_id, brain_dir
    return None, None


def db_candidates(brain_dir):
    dirs = []
    env_dir = os.environ.get("AGY_APP_DATA_DIR")
    if env_dir:
        dirs.append(Path(env_dir))
    if brain_dir is not None:
        dirs.append(brain_dir.parent)
    dirs.append(Path.home() / ".gemini" / "antigravity-cli")
    seen = set()
    out = []
    for d in dirs:
        db_path = d / "conversation_summaries.db"
        key = os.path.abspath(str(db_path))
        if key in seen:
            continue
        seen.add(key)
        if db_path.is_file():
            out.append(db_path)
    return out


def query_summary(conv_id, brain_dir):
    if not conv_id:
        return None
    for db_path in db_candidates(brain_dir):
        conn = None
        try:
            uri = "file:" + urllib.parse.quote(str(db_path)) + "?mode=ro"
            conn = sqlite3.connect(uri, uri=True)
            row = conn.execute(
                "SELECT workspace_uris, parent_conversation_id, nesting_depth "
                "FROM conversation_summaries WHERE conversation_id = ?",
                (conv_id,),
            ).fetchone()
            if row is not None:
                return row
        except sqlite3.Error:
            continue
        finally:
            if conn is not None:
                try:
                    conn.close()
                except sqlite3.Error:
                    pass
    return None


def resolve_inline_cwd(session_path):
    try:
        with open(session_path, "r", encoding="utf-8", errors="replace") as fh:
            for idx, line in enumerate(fh):
                if idx >= 25:
                    break
                s = line.strip()
                if not s:
                    continue
                try:
                    obj = json.loads(s)
                except ValueError:
                    continue
                if isinstance(obj, dict):
                    cwd = obj.get("cwd")
                    if isinstance(cwd, str) and cwd.startswith("/"):
                        return os.path.realpath(cwd)
    except OSError:
        return None
    return None


def resolve_workspace_uri(raw_uris):
    if not raw_uris:
        return None
    try:
        uris = json.loads(raw_uris) if isinstance(raw_uris, str) else raw_uris
    except ValueError:
        return None
    if not isinstance(uris, list):
        return None
    for uri in uris:
        if not isinstance(uri, str):
            continue
        if uri.startswith("file://"):
            path = urllib.parse.unquote(uri[7:])
        elif uri.startswith("/"):
            path = uri
        else:
            continue
        if path.startswith("/"):
            return os.path.realpath(path)
    return None


def main(argv):
    if len(argv) < 2:
        return 2
    if argv[1] == "--is-sidechain":
        if len(argv) < 3 or not argv[2]:
            return 2
        conv_id, brain_dir = extract_conv_and_brain(argv[2])
        row = query_summary(conv_id, brain_dir)
        if row is not None:
            _, parent_id, depth = row
            is_side = (depth or 0) > 0 or bool(parent_id and str(parent_id).strip())
            print("true" if is_side else "false")
        else:
            print("false")
        return 0

    session_path = argv[1]
    if not os.path.isfile(session_path) or not os.access(session_path, os.R_OK):
        return 1

    inline = resolve_inline_cwd(session_path)
    if inline:
        print(inline)
        return 0

    conv_id, brain_dir = extract_conv_and_brain(session_path)
    row = query_summary(conv_id, brain_dir)
    if row is not None:
        resolved = resolve_workspace_uri(row[0])
        if resolved:
            print(resolved)
            return 0
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
