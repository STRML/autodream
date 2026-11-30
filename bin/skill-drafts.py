import contextlib
import ctypes
import datetime
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile
from collections import Counter


BIN = Path(__file__).resolve().parent
HOME = Path.home()
STATE = Path(os.environ["AUTODREAM_DIR"]).resolve()
DREAMS = Path(os.environ.get("DREAMS_DIR", HOME / ".claude/dreams")).resolve()
DRAFTS = STATE / "skill-drafts"
AGENTS = Path(os.environ.get("AGENTS_SKILLS_DIR", HOME / ".agents/skills"))
CLAUDE = Path(os.environ.get("CLAUDE_SKILLS_DIR", HOME / ".claude/skills"))
NAME = re.compile(r"[a-z0-9]+(?:-[a-z0-9]+)*")
DATE = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}")
HASH = re.compile(r"[0-9a-f]{12}")
FILE_PATH = re.compile(r"SKILL\.md|scripts/[a-z0-9][a-z0-9._-]*|references/[a-z0-9][a-z0-9._-]*\.md")
FRONTMATTER = re.compile(r"\A---\r?\n[\s\S]+?\r?\n---(?:\r?\n|\Z)")
BYPASS = ("dangerouslyDisableSandbox", "--dangerously-skip-permissions", "bypassPermissions")
CREDENTIAL = re.compile(
    r"-----BEGIN [A-Z ]*PRIVATE KEY-----|\b(?:sk|rk|pk)[-_](?:live|test|ant|proj)[-_A-Za-z0-9]{12,}"
    r"|\bgh[pousr]_[A-Za-z0-9]{20,}|\bgithub_pat_[A-Za-z0-9_]{20,}|\bxox[abprs]-[A-Za-z0-9-]{10,}"
    r"|\bAKIA[0-9A-Z]{16}\b|\bAIza[0-9A-Za-z_-]{30,}|\beyJ[A-Za-z0-9_-]{20,}\.[A-Za-z0-9_-]{20,}\."
)
FILE_LIMIT = 64 * 1024
TOTAL_LIMIT = 256 * 1024
ANSWER_LIMIT = 6 * TOTAL_LIMIT + 16 * 1024
RENAME_SWAP = 2
RENAME_EXCHANGE = 2
AT_FDCWD = -100
REPORT_CHECK = '. "$1" && report_finishes "$2" "$3"'
HASH_WORKLIST = """
. "$1" || exit 1
while IFS= read -r path || [ -n "$path" ]; do
    [ -n "$path" ] || continue
    hash=$(session_hash "$path") || exit 1
    printf '%s\\0%s\\0' "$hash" "$path"
done
"""


class Unconfined(Exception):
    pass


def valid_name(value):
    return isinstance(value, str) and len(value) <= 48 and bool(NAME.fullmatch(value))


def valid_date(value):
    if not isinstance(value, str) or not DATE.fullmatch(value):
        return False
    try:
        datetime.date.fromisoformat(value)
    except ValueError:
        return False
    return True


def regular_file(path):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    if not stat.S_ISREG(os.fstat(fd).st_mode):
        os.close(fd)
        raise OSError(f"expected a regular file at {path}")
    return os.fdopen(fd, "rb")


def unique_object(items):
    obj = dict(items)
    if len(obj) != len(items):
        raise ValueError("duplicate JSON key")
    return obj


def json_object(raw):
    result = json.loads(raw.decode("utf-8"), object_pairs_hook=unique_object)
    if not isinstance(result, dict):
        raise ValueError("expected one JSON object")
    return result


def read_candidate(raw):
    candidate = json_object(raw)
    if candidate.keys() != {"name", "trigger", "scope", "evidence", "steps", "script"}:
        raise ValueError("candidate fields")
    if not valid_name(candidate["name"]):
        raise ValueError("candidate name")
    trigger, scope, script = (candidate[key] for key in ("trigger", "scope", "script"))
    if not isinstance(trigger, str) or not trigger.strip() or len(trigger) > 300:
        raise ValueError("candidate trigger")
    if not isinstance(scope, str) or not scope.strip() or scope in (".", ".."):
        raise ValueError("candidate scope")
    if any(char in "/\\" or ord(char) < 32 or ord(char) == 127 for char in scope):
        raise ValueError("candidate scope")
    if script is not None and (not isinstance(script, str) or len(script) > 300):
        raise ValueError("candidate script")
    steps, evidence = candidate["steps"], candidate["evidence"]
    if not isinstance(steps, list) or not 2 <= len(steps) <= 8:
        raise ValueError("candidate steps")
    if any(not isinstance(step, str) or not step.strip() for step in steps):
        raise ValueError("candidate step")
    if not isinstance(evidence, list) or not 1 <= len(evidence) <= 5:
        raise ValueError("candidate evidence")
    for item in evidence:
        if not isinstance(item, dict) or item.keys() != {"date", "hash"}:
            raise ValueError("evidence fields")
        if not valid_date(item["date"]) or not isinstance(item["hash"], str) or not HASH.fullmatch(item["hash"]):
            raise ValueError("evidence date or hash")
    for item in (trigger, scope, script or "", *steps):
        if "\0" in item:
            raise ValueError("candidate NUL")
        item.encode("utf-8")
    return candidate


def read_answer(path, name):
    with regular_file(path) as reply:
        raw = reply.read(ANSWER_LIMIT + 1)
    if len(raw) > ANSWER_LIMIT:
        raise ValueError("answer exceeds its JSON byte limit")
    answer = json_object(raw)
    files = answer.get("files")
    if answer.keys() != {"name", "files"} or answer["name"] != name:
        raise ValueError("answer name or fields")
    if not isinstance(files, list) or not 1 <= len(files) <= 8:
        raise ValueError("draft file count")
    contents = {}
    for entry in files:
        if not isinstance(entry, dict) or entry.keys() != {"path", "content"}:
            raise ValueError("draft file fields")
        rel, content = entry["path"], entry["content"]
        if not isinstance(rel, str) or not FILE_PATH.fullmatch(rel) or rel in contents:
            raise ValueError("draft path")
        if not isinstance(content, str) or "\0" in content or any(word in content for word in BYPASS) or CREDENTIAL.search(content):
            raise ValueError("draft content")
        data = content.encode("utf-8")
        if len(data) > FILE_LIMIT:
            raise ValueError("draft file exceeds 64 KiB")
        contents[rel] = data
    if "SKILL.md" not in contents or not FRONTMATTER.match(contents["SKILL.md"].decode("utf-8")):
        raise ValueError("missing SKILL.md frontmatter")
    if sum(map(len, contents.values())) > TOTAL_LIMIT:
        raise ValueError("draft exceeds 256 KiB")
    return contents


def support(name):
    installed = STATE / name
    return installed if installed.is_file() else BIN / name


def worklist(day):
    folder = STATE / "findings" / day
    if folder.is_symlink():
        raise OSError("session worklist directory is a symlink")
    command = ["/bin/bash", "-c", HASH_WORKLIST, "skill-drafts", BIN / "lib-project.sh"]
    snapshot = os.environ.get("AUTODREAM_SKILL_SESSION_LEDGERS")
    with regular_file(folder / "sessions.txt") as source:
        if snapshot is None:
            raw = subprocess.check_output(command, stdin=source)
        else:
            trusted = dict(line.split("\t", 1) for line in snapshot.splitlines())
            work = source.read()
            if hashlib.sha256(work).hexdigest() != trusted.get(day):
                raise OSError("session worklist differs from the runner snapshot")
            raw = subprocess.check_output(command, input=work)
    paths = {}
    entries = raw.split(b"\0")
    for key, value in zip(entries[::2], entries[1::2]):
        digest, path = key.decode("ascii"), Path(os.fsdecode(value))
        if digest in paths and paths[digest] != path:
            paths[digest] = None
        else:
            paths[digest] = path
    return paths


def resolve_evidence(candidate, ledgers, counts):
    resolved = []
    seen = set()
    for item in candidate["evidence"]:
        day, digest = item["date"], item["hash"]
        if day not in ledgers:
            try:
                ledgers[day] = worklist(day)
            except (OSError, subprocess.CalledProcessError):
                ledgers[day] = None
        if ledgers[day] is None:
            raise OSError(f"sessions.txt could not be read for {day}")
        path = ledgers[day].get(digest)
        if path is None or not path.is_absolute() or path.is_symlink() or not path.is_file():
            counts["unresolved"] += 1
        elif (day, digest) not in seen:
            resolved.append((item, path))
            seen.add((day, digest))
    return resolved


def draft_root(create=False):
    if DRAFTS.is_symlink():
        raise OSError("draft root is a symlink")
    for root in (HOME / ".agents", HOME / ".claude/skills", HOME / ".codex", HOME / ".omp", AGENTS, CLAUDE):
        resolved = root.resolve()
        if resolved == DRAFTS or resolved in DRAFTS.parents:
            raise OSError("draft root falls inside a harness skill directory")
    if create:
        DRAFTS.mkdir(mode=0o700, exist_ok=True, parents=True)
    if DRAFTS.exists() and not DRAFTS.is_dir():
        raise OSError("draft root is not a directory")
    return DRAFTS


@contextlib.contextmanager
def draft_lock(root):
    fd = os.open(root / ".lock", os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    with os.fdopen(fd, "rb") as lock:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            raise OSError("draft lock is not a regular file")
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield


def clean_stages(root):
    for path in root.glob(".stage-*"):
        if path.is_dir() and not path.is_symlink():
            shutil.rmtree(path)


@contextlib.contextmanager
def draft_stage(root):
    stage = Path(tempfile.mkdtemp(prefix=".stage-", dir=root))
    try:
        yield stage
    finally:
        try:
            shutil.rmtree(stage)
        except OSError as error:
            print(f"WARNING: skill-drafts: could not remove stage: {error}", file=sys.stderr)


def read_manifest(folder):
    if folder.is_symlink() or not folder.is_dir():
        return None
    try:
        with regular_file(folder / "MANIFEST.json") as manifest:
            return json_object(manifest.read(16 * 1024))
    except (OSError, ValueError):
        return None


def evidence_ids(items):
    return {(item["date"], item["hash"]) for item in items}


def unchanged(destination, evidence):
    manifest = read_manifest(destination)
    if manifest is None or manifest.get("name") != destination.name:
        return False
    skill = destination / "SKILL.md"
    if not skill.is_file() or skill.is_symlink():
        return False
    try:
        return evidence_ids(manifest.get("evidence", [])) == evidence_ids(evidence)
    except (TypeError, KeyError):
        return False


def exclusions(folder):
    installed = set()
    declined = set()
    inventory = folder / "skills-inventory.txt"
    if inventory.exists():
        for line in inventory.read_text(encoding="utf-8").splitlines():
            listed = line.split("\t", 1)[0].strip()
            installed.update((listed, listed.rsplit(":", 1)[-1]))
    notes = folder / "operator-notes.md"
    if notes.exists():
        expired = False
        for line in notes.read_text(encoding="utf-8").splitlines():
            if line.startswith("## "):
                expired = line.startswith("## Expired in ")
            if not expired:
                match = re.fullmatch(
                    r"(?:- \[[^\]]+\] (?:\(expires [^)]+\) )?)?skill candidate ([a-z0-9-]+) declined",
                    line.strip(),
                )
                if match:
                    declined.add(match[1])
    return installed, declined


def confined_tool(confiner):
    try:
        probe = subprocess.check_output(["/bin/bash", confiner, "probe"]).decode("ascii").strip()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        raise Unconfined("confinement probe failed") from error
    if probe not in ("yes\tsandbox-exec", "yes\tbwrap"):
        raise Unconfined(probe)
    return probe.split("\t")[1]


def engine_prefix(confiner, tool, stage):
    if ":" in str(STATE) or ":" in str(DREAMS):
        raise Unconfined("a protected path contains a colon")
    env = dict(os.environ, L1_CONFINE_PROTECT=f"{STATE}:{DREAMS}", L1_CONFINE_TOOL=tool,
               L1_STAGE_ROOT=str(stage.parent), AUTODREAM_L1_WRITES_EXTRA="")
    try:
        raw = subprocess.check_output(
            ["/bin/bash", confiner, "engine-prefix", BIN.parent / "adapters/claude/adapter.sh", stage],
            env=env,
        )
        args = raw.rstrip(b"\0").split(b"\0")
        if not args[0] or not raw.endswith(b"\0"):
            raise Unconfined("engine prefix is empty or malformed")
        prefix = [os.fsdecode(arg) for arg in args]
        subprocess.run([*prefix, "/bin/sh", "-c", ":"], check=True, stdin=subprocess.DEVNULL)
    except (OSError, subprocess.CalledProcessError) as error:
        raise Unconfined("the engine confinement profile could not start") from error
    return prefix


def slim_evidence(stage, resolved):
    transcripts = []
    env = dict(os.environ, AUTODREAM_SLIM_CAP=str(TOTAL_LIMIT - 256),
               AUTODREAM_SLIM_MAXLINE="400", AUTODREAM_SLIM_FULL="0")
    for index, (item, path) in enumerate(resolved[:3], 1):
        slim = stage / f"transcript-{index}.jsonl"
        subprocess.run(["/bin/bash", support("slim-transcript.sh"), path, slim], env=env, check=True)
        if not slim.is_file() or not 0 < slim.stat().st_size <= TOTAL_LIMIT:
            raise ValueError("slim transcript is empty or exceeds 256 KiB")
        transcripts.append(dict(item, path=str(slim)))
    return transcripts


def worker_answer(prefix, stage, candidate, transcripts, model, seconds):
    timeout = shutil.which("timeout") or shutil.which("gtimeout")
    if not timeout:
        raise OSError("timeout or gtimeout is required for skill drafts")
    request = json.dumps(dict(candidate=candidate, transcripts=transcripts), ensure_ascii=True)
    prompt = support("SKILL_DRAFT.md")
    if not prompt.is_file():
        prompt = BIN.parent / "prompts/SKILL_DRAFT.md"
    answer = stage / "answer.json"
    temporary = stage / "tmp"
    temporary.mkdir()
    env = dict(os.environ, TMPDIR=str(temporary), TMP=str(temporary), TEMP=str(temporary),
               CLAUDE_CODE_DISABLE_CLAUDE_MDS="1", DISABLE_TELEMETRY="1", DISABLE_ERROR_REPORTING="1")
    text = f"AUTODREAM_SKILL_DRAFT\n{answer}\n{request}\n\n{prompt.read_text(encoding='utf-8')}"
    result = subprocess.run(
        [timeout, "--kill-after=5s", f"{seconds}s", *prefix,
         os.environ.get("CLAUDE_BIN", str(HOME / ".local/bin/claude")),
         "--print", "--model", model, "--no-session-persistence", "--tools", "Read", "Write",
         "--disable-slash-commands", "--strict-mcp-config", "--settings", '{"disableAllHooks":true}',
         "--permission-mode", "bypassPermissions"],
        cwd=stage, env=env, input=text.encode("utf-8"), stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    if result.returncode != 0:
        raise ValueError(f"worker exited with status {result.returncode}")
    return read_answer(answer, candidate["name"])


def check_script(file, data, cache):
    shebang = data.split(b"\n", 1)[0] if data.startswith(b"#!") else b""
    if file.suffix in (".sh", ".bash") or re.search(rb"\b(?:ba|da|z|k)?sh\b", shebang):
        env = dict(os.environ)
        env.pop("BASH_ENV", None)
        env.pop("ENV", None)
        subprocess.run(["/bin/bash", "-n", file], env=env, stderr=subprocess.DEVNULL, check=True)
    if file.suffix in (".py", ".pyw") or re.search(rb"\bpython[0-9.]*\b", shebang):
        subprocess.run([sys.executable, "-I", "-X", f"pycache_prefix={cache}",
                        "-m", "py_compile", file], stderr=subprocess.DEVNULL, check=True)


def replace_draft(staged, destination):
    if destination.is_symlink():
        raise OSError("draft destination is a symlink")
    if not destination.exists():
        staged.rename(destination)
        return
    if not destination.is_dir():
        raise OSError("draft destination is not a directory")
    libc = ctypes.CDLL(None, use_errno=True)
    src, dst = map(os.fsencode, (staged, destination))
    if sys.platform == "darwin":
        rc = libc.renamex_np(src, dst, ctypes.c_uint(RENAME_SWAP))
    elif sys.platform == "linux" and hasattr(libc, "renameat2"):
        rc = libc.renameat2(AT_FDCWD, src, AT_FDCWD, dst, ctypes.c_uint(RENAME_EXCHANGE))
    else:
        raise OSError("atomic directory exchange is unavailable")
    if rc != 0:
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error))


def publish(stage, contents, destination, candidate, evidence, day, model):
    staged = stage / "publish"
    cache = stage / "pycache"
    staged.mkdir()
    for rel, data in contents.items():
        file = staged / rel
        file.parent.mkdir(exist_ok=True)
        file.write_bytes(data)
        if rel.startswith("scripts/"):
            file.chmod(0o700)
            check_script(file, data, cache)
    manifest = {key: candidate[key] for key in ("name", "trigger", "scope")}
    manifest.update(evidence=evidence, report_date=day, model=model,
                    drafted_at=datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"))
    (staged / "MANIFEST.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    replace_draft(staged, destination)


def print_summary(counts):
    for key in sorted(counts.keys() - {"written", "skipped", "failed", "candidates"}):
        print(f"skill_drafts_{key}: {counts[key]}")
    fields = " ".join(f"{key}={counts[key]}" for key in ("written", "skipped", "failed", "candidates"))
    print(f"skill_drafts: {fields}")


def skip(counts, reason):
    counts["skipped"] += 1
    counts[reason] += 1


def draft_candidates(root, rows, day, limit, counts):
    folder = STATE / "findings" / day
    installed, declined = exclusions(folder)
    model = os.environ.get("AUTODREAM_SKILL_DRAFT_MODEL") or "claude-sonnet-5-5"
    seconds = int(os.environ.get("AUTODREAM_SKILL_DRAFT_TIMEOUT", "600"))
    if seconds < 1:
        raise ValueError("draft timeout must be positive")
    ledgers = {}
    confiner = support("l1-confine.sh")
    tool = None
    attempts = 0
    for raw in rows:
        try:
            candidate = read_candidate(raw)
        except (ValueError, RecursionError):
            skip(counts, "malformed")
            continue
        name = candidate["name"]
        if name in installed or (AGENTS / name).is_dir() or (CLAUDE / name).is_dir():
            skip(counts, "installed")
            continue
        if name in declined:
            skip(counts, "declined")
            continue
        try:
            resolved = resolve_evidence(candidate, ledgers, counts)
            if not resolved:
                skip(counts, "no_evidence")
                continue
            evidence = [item for item, _ in resolved]
            destination = root / name
            if unchanged(destination, evidence):
                skip(counts, "unchanged")
                continue
            attempts += 1
            if tool is None:
                tool = confined_tool(confiner)
            with draft_stage(root) as stage:
                worker = stage / "worker"
                worker.mkdir()
                prefix = engine_prefix(confiner, tool, worker)
                transcripts = slim_evidence(worker, resolved)
                contents = worker_answer(prefix, worker, candidate, transcripts, model, seconds)
                publish(stage, contents, destination, candidate, evidence, day, model)
            counts["written"] += 1
        except (OSError, ValueError, RecursionError, subprocess.CalledProcessError) as error:
            print(f"WARNING: skill-drafts: {name}: {error}", file=sys.stderr)
            counts["failed"] += 1
        if attempts >= limit:
            break


def build(day):
    if os.environ.get("AUTODREAM_SKILL_DRAFTS") == "0":
        print("skill_drafts: off")
        return
    rc = subprocess.run(["/bin/bash", "-c", REPORT_CHECK, "skill-drafts", BIN / "report-format.sh",
                         DREAMS / f"{day}.md", day]).returncode
    if rc != 0:
        print("skill_drafts: no report")
        return
    folder = STATE / "findings" / day
    stats = folder / "run-stats.txt"
    if stats.exists():
        with regular_file(stats) as report_stats:
            if any(line.startswith(b"procedures: ") for line in report_stats):
                print("skill_drafts: unmeasured")
                return
    try:
        with regular_file(folder / "skill-candidates.jsonl") as records:
            rows = [line for line in records if line.strip()]
    except FileNotFoundError:
        rows = []
    counts = Counter(candidates=len(rows))
    limit = int(os.environ.get("AUTODREAM_SKILL_DRAFTS_MAX", "5"))
    if limit < 0:
        raise ValueError("draft limit must be nonnegative")
    try:
        root = draft_root(create=bool(rows and limit))
        if root.exists():
            with draft_lock(root):
                clean_stages(root)
                if rows and limit:
                    draft_candidates(root, rows, day, limit, counts)
    except Unconfined as error:
        print(f"skill-drafts: {error}", file=sys.stderr)
        print("skill_drafts: unconfined")
        return
    except OSError as error:
        print(f"skill-drafts: {error}", file=sys.stderr)
        counts["failed"] += min(limit, len(rows))
    print_summary(counts)


def list_drafts():
    root = draft_root()
    if not root.exists():
        return
    for folder in sorted(root.iterdir()):
        if not valid_name(folder.name):
            continue
        manifest = read_manifest(folder)
        skill = folder / "SKILL.md"
        if not manifest or manifest.get("name") != folder.name or skill.is_symlink() or not skill.is_file():
            continue
        day, trigger = manifest.get("report_date"), manifest.get("trigger")
        if valid_date(day) and isinstance(trigger, str):
            print(f"{folder.name}\t{day}\t{' '.join(trigger.split())}")


def drop_draft(name):
    root = draft_root()
    if not root.exists():
        return
    with draft_lock(root):
        target = root / name
        if target.is_symlink() or (target.exists() and not target.is_dir()):
            raise OSError("refusing to drop a symlink or a non-directory")
        if target.exists():
            shutil.rmtree(target)


def main(args):
    os.umask(0o077)
    try:
        if args == ["--list"]:
            list_drafts()
        elif len(args) == 2 and args[0] == "--drop" and valid_name(args[1]):
            drop_draft(args[1])
        elif len(args) == 1 and valid_date(args[0]):
            build(args[0])
        else:
            print("usage: skill-drafts.sh DATE | --list | --drop NAME", file=sys.stderr)
            return 2
    except (OSError, ValueError) as error:
        print(f"skill-drafts: {error}", file=sys.stderr)
        return 2 if args and args[0].startswith("--") else 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
