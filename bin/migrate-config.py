#!/usr/bin/env python3
import fcntl
import os
import re
import shutil
import stat
import sys
import tempfile
from pathlib import Path

ASSIGN_RE = re.compile(r"^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$")
COMMENT_ASSIGN_RE = re.compile(r"^\s*#\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$")


def normalize_val(raw):
    s = raw.strip()
    if len(s) >= 2 and s[0] == s[-1] and s[0] in ("'", '"'):
        return s[1:-1]
    in_sq = False
    in_dq = False
    for idx, ch in enumerate(s):
        if ch == "'" and not in_dq:
            in_sq = not in_sq
        elif ch == '"' and not in_sq:
            in_dq = not in_dq
        elif ch == "#" and not in_sq and not in_dq and (idx == 0 or s[idx - 1].isspace()):
            s = s[:idx].rstrip()
            break
    if len(s) >= 2 and s[0] == s[-1] and s[0] in ("'", '"'):
        return s[1:-1]
    return s


def parse_assignments(lines, include_commented=False):
    found = {}
    for line in lines:
        m = ASSIGN_RE.match(line)
        if m:
            found[m.group(1)] = (line, normalize_val(m.group(2)))
            continue
        if include_commented:
            cm = COMMENT_ASSIGN_RE.match(line)
            if cm and cm.group(1) not in found:
                found[cm.group(1)] = (line, normalize_val(cm.group(2)))
    return found


def load_base(base_path):
    if not base_path:
        return {}
    p = Path(base_path)
    if not p.is_file():
        return {}
    try:
        lines = p.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return {}
    parsed = parse_assignments(lines, include_commented=True)
    return {k: v for k, (_, v) in parsed.items()}


def merge_three_way(old_lines, new_lines, base_vals):
    old_map = parse_assignments(old_lines, include_commented=False)
    new_map = parse_assignments(new_lines, include_commented=False)

    last_new_idx = {}
    for idx, line in enumerate(new_lines):
        m = ASSIGN_RE.match(line)
        if m:
            last_new_idx[m.group(1)] = idx

    out = []
    conflicts = []
    seen_keys = set()

    for idx, line in enumerate(new_lines):
        m = ASSIGN_RE.match(line)
        if not m:
            out.append(line)
            continue
        key = m.group(1)
        if idx != last_new_idx.get(key):
            out.append(line)
            continue
        seen_keys.add(key)
        if key not in old_map:
            out.append(line)
            continue
        old_line, old_val = old_map[key]
        _, new_val = new_map[key]
        if old_val == new_val:
            out.append(line)
            continue
        base_val = base_vals.get(key)
        if base_val is not None and new_val == base_val and old_val != base_val:
            out.append(old_line)
        elif base_val is not None and old_val == base_val and new_val != base_val:
            out.append(line)
        else:
            conflicts.append((key, old_line))
            out.append(f"# autodream-merge-conflict (from legacy config): {old_line.strip()}")
            out.append(line)

    extras = []
    seen_old = set()
    for line in old_lines:
        m = ASSIGN_RE.match(line)
        if not m:
            continue
        key = m.group(1)
        if key in seen_keys or key in seen_old:
            continue
        seen_old.add(key)
        extras.append(old_map[key][0])

    if extras:
        if out and out[-1].strip() != "":
            out.append("")
        out.append("# migrated from ~/.claude/autodream/config")
        out.extend(extras)

    text = "\n".join(out)
    if text and not text.endswith("\n"):
        text += "\n"
    return text, conflicts


def atomic_write_text(dest, text, mode):
    fd, tmp_name = tempfile.mkstemp(prefix=".config.tmp.", dir=str(dest.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(text)
            fh.flush()
            os.fsync(fh.fileno())
        os.chmod(tmp_name, mode)
        os.replace(tmp_name, str(dest))
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def migrate(old_path, new_path, base_path=None):
    old_p = Path(old_path)
    new_p = Path(new_path)

    if not old_p.exists():
        return 0
    if not old_p.is_file():
        return 1

    try:
        if new_p.exists() and os.path.samefile(str(old_p), str(new_p)):
            return 0
    except OSError:
        pass

    try:
        new_p.parent.mkdir(parents=True, exist_ok=True)
    except OSError as exc:
        print(f"autodream: cannot create {new_p.parent}: {exc}", file=sys.stderr)
        return 1

    lock_path = new_p.parent / ".config-migrate.lock"
    try:
        lock_fd = os.open(str(lock_path), os.O_CREAT | os.O_RDWR, 0o600)
    except OSError as exc:
        print(f"autodream: cannot lock {lock_path}: {exc}", file=sys.stderr)
        return 1

    try:
        fcntl.flock(lock_fd, fcntl.LOCK_EX)
        if not old_p.exists():
            return 0

        old_mode = stat.S_IMODE(old_p.stat().st_mode) & 0o777
        if not old_mode:
            old_mode = 0o600

        if not new_p.exists():
            fd, tmp_name = tempfile.mkstemp(prefix=".config.tmp.", dir=str(new_p.parent))
            try:
                os.close(fd)
                shutil.copyfile(str(old_p), tmp_name)
                os.chmod(tmp_name, old_mode)
                os.replace(tmp_name, str(new_p))
            except Exception as exc:
                try:
                    os.unlink(tmp_name)
                except OSError:
                    pass
                print(f"autodream: config migration failed: {exc}", file=sys.stderr)
                return 1
            os.unlink(str(old_p))
            print(f"autodream: migrated config {old_p} -> {new_p}", file=sys.stderr)
            return 0

        old_lines = old_p.read_text(encoding="utf-8", errors="replace").splitlines()
        new_lines = new_p.read_text(encoding="utf-8", errors="replace").splitlines()
        base_vals = load_base(base_path)
        merged, conflicts = merge_three_way(old_lines, new_lines, base_vals)
        new_mode = stat.S_IMODE(new_p.stat().st_mode) & 0o777
        atomic_write_text(new_p, merged, new_mode or old_mode)
        os.unlink(str(old_p))
        if conflicts:
            names = ", ".join(k for k, _ in conflicts)
            print(
                f"autodream: 3-way merged {old_p} -> {new_p} (kept newer values for conflicting keys: {names}; legacy lines preserved as comments)",
                file=sys.stderr,
            )
        else:
            print(f"autodream: 3-way merged {old_p} -> {new_p} and removed legacy config", file=sys.stderr)
        return 0
    except OSError as exc:
        print(f"autodream: config migration error: {exc}", file=sys.stderr)
        return 1
    finally:
        try:
            fcntl.flock(lock_fd, fcntl.LOCK_UN)
        except OSError:
            pass
        try:
            os.close(lock_fd)
        except OSError:
            pass


def main(argv):
    if len(argv) < 3 or len(argv) > 4:
        print("usage: migrate-config.py <old-config> <new-config> [base-config]", file=sys.stderr)
        return 2
    base = argv[3] if len(argv) == 4 and argv[3] else None
    return migrate(argv[1], argv[2], base)


if __name__ == "__main__":
    sys.exit(main(sys.argv))
