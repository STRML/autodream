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
SCOPE_DIGEST = re.compile(r"~[0-9a-f]{64}")
PUBLISHED = "published.txt"
DROPPED = "dropped.txt"
FILE_PATH = re.compile(r"SKILL\.md|scripts/[a-z0-9][a-z0-9._-]*|references/[a-z0-9][a-z0-9._-]*\.md")
FRONTMATTER = re.compile(r"\A---\r?\n([\s\S]+?)\r?\n---(?:\r?\n|\Z)")
FIELD = re.compile(r"([A-Za-z0-9_-]+)[ \t]*:(?:[ \t]+(.*))?")
ONE_LINE_VALUE = re.compile(r"""[A-Za-z0-9(].*|[|>][-+0-9]*|"(?:[^"\\]|\\.)*"|'(?:[^']|'')*'""")
NAME_VALUE = re.compile(r"""(['"]?)([a-z0-9-]+)\1(?:[ \t]+#.*)?""")
BYPASS = ("dangerouslyDisableSandbox", "--dangerously-skip-permissions", "bypassPermissions")
CREDENTIAL = re.compile(
    r"-----BEGIN [A-Z ]*PRIVATE KEY-----|\b(?:sk|rk|pk)[-_](?:live|test|ant|proj)[-_A-Za-z0-9]{12,}"
    r"|\bgh[pousr]_[A-Za-z0-9]{20,}|\bgithub_pat_[A-Za-z0-9_]{20,}|\bxox[abprs]-[A-Za-z0-9-]{10,}"
    r"|\bAKIA[0-9A-Z]{16}\b|\bAIza[0-9A-Za-z_-]{30,}|\beyJ[A-Za-z0-9_-]{20,}\.[A-Za-z0-9_-]{20,}\."
)
FILE_LIMIT = 64 * 1024
TOTAL_LIMIT = 256 * 1024
MANIFEST_LIMIT = 256 * 1024
STEP_LIMIT = 2000
SCOPE_LIMIT = 255
SLIM_SHAPES = ((100000, 100000, 2500), (240, 200, 2500), (160, 140, 2500), (120, 100, 2000), (80, 80, 1500), (60, 60, 1000))
STDERR_LIMIT = 2000
ANSWER_LIMIT = 6 * TOTAL_LIMIT + 16 * 1024
RENAME_SWAP = 2
RENAME_EXCHANGE = 2
AT_FDCWD = -100
REPORT_CHECK = '. "$1" && report_finishes "$2" "$3"'
PROJECT_SOURCE = '. "$1" && adapter_run "$2" project "$3"'
NORMALIZE_SOURCE = """
. "$1" || exit 1
if ! _adapter_ok "$2"; then
    printf 'unknown or unavailable evidence source: %s\\n' "$2" >&2
    exit 1
fi
if [ "$(adapter_manifest_get "$2" '.normalize')" = true ]; then
    adapter_run "$2" normalize "$3" "$4" && [ -s "$4" ]
fi
"""


class Unconfined(Exception):
    pass


class SnapshotMismatch(OSError):
    pass


def valid_name(value):
    return isinstance(value, str) and len(value) <= 48 and bool(NAME.fullmatch(value))


def valid_scope(value):
    return (
        isinstance(value, str) and bool(value.strip()) and len(value) <= SCOPE_LIMIT and value not in (".", "..")
        and value.splitlines() == [value]
        and not any(char in "/\\" or ord(char) < 32 or ord(char) == 127 or 0xD800 <= ord(char) <= 0xDFFF
                    for char in value)
    )


def draft_key(name, scope):
    if scope == "global":
        return name
    suffix = scope if valid_name(scope) else "~" + hashlib.sha256(scope.encode("utf-8")).hexdigest()
    return f"{name}--{suffix}"


def decline_key(name, scope):
    return name if scope == "global" else f"{name}--{scope}"


def valid_draft_key(value):
    name, separator, scope = value.partition("--")
    return valid_name(name) and (not separator or (
        scope != "global" and (valid_name(scope) or bool(SCOPE_DIGEST.fullmatch(scope)))
    ))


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
    if not valid_scope(scope):
        raise ValueError("candidate scope")
    if script is not None and (not isinstance(script, str) or len(script) > 300):
        raise ValueError("candidate script")
    steps, evidence = candidate["steps"], candidate["evidence"]
    if not isinstance(steps, list) or not 2 <= len(steps) <= 8:
        raise ValueError("candidate steps")
    if any(not isinstance(step, str) or not step.strip() or len(step) > STEP_LIMIT for step in steps):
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


def frontmatter_name(text):
    block = FRONTMATTER.match(text)
    name = key = None
    for line in block[1].replace("\r\n", "\n").split("\n") if block else ():
        if len(line.splitlines()) > 1:
            return None
        if not line.strip() or line.startswith("#"):
            continue
        if line.startswith((" ", "\t", "- ")):
            if key in (None, "name"):
                return None
            continue
        field = FIELD.fullmatch(line)
        if not field:
            return None
        key, value = field[1], (field[2] or "").rstrip()
        if key == "name":
            named = NAME_VALUE.fullmatch(value)
            if name or not named:
                return None
            name = named[2]
        elif not name and not ONE_LINE_VALUE.fullmatch(value):
            return None
    return name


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
    if "SKILL.md" not in contents or frontmatter_name(contents["SKILL.md"].decode("utf-8")) != name:
        raise ValueError("SKILL.md frontmatter is missing, unsupported or does not name the skill")
    if sum(map(len, contents.values())) > TOTAL_LIMIT:
        raise ValueError("draft exceeds 256 KiB")
    return contents


def support(name):
    installed = STATE / name
    return installed if installed.is_file() else BIN / name


def ledger_bytes(folder, name, expected):
    with regular_file(folder / name) as source:
        data = source.read()
    if expected is not None and hashlib.sha256(data).hexdigest() != expected:
        raise SnapshotMismatch(f"{name} differs from the runner snapshot")
    return data


def worklist(day, snapshots):
    folder = STATE / "findings" / day
    if folder.is_symlink():
        raise OSError("session worklist directory is a symlink")
    if snapshots is not None and day not in snapshots:
        raise OSError(f"no runner snapshot for {day}")
    expected_work, expected_sources = snapshots[day] if snapshots is not None else (None, None)
    work = ledger_bytes(folder, "sessions.txt", expected_work)
    source_map = ledger_bytes(folder, "sessions-source.txt", expected_sources)
    sources = {}
    for line in source_map.decode("ascii").splitlines():
        digest, source = line.split("\t")
        if digest in sources:
            raise ValueError("duplicate hash in sessions-source.txt")
        sources[digest] = source
    paths = {}
    for line in filter(None, work.split(b"\n")):
        digest, path = hashlib.sha1(line).hexdigest()[:12], Path(os.fsdecode(line))
        if digest in paths and paths[digest] != path:
            paths[digest] = None
        else:
            paths[digest] = path
    return paths, sources


def resolve_evidence(candidate, ledgers, snapshots, counts):
    resolved = []
    seen = set()
    for item in candidate["evidence"]:
        day, digest = item["date"], item["hash"]
        if (day, digest) in seen:
            continue
        seen.add((day, digest))
        if day not in ledgers:
            try:
                ledgers[day] = worklist(day, snapshots)
            except SnapshotMismatch:
                raise
            except (OSError, ValueError, subprocess.CalledProcessError):
                ledgers[day] = None
        if ledgers[day] is None:
            counts["unreadable"] += 1
            continue
        paths, sources = ledgers[day]
        path = paths.get(digest)
        source = sources.get(digest)
        try:
            usable = path is not None and path.is_absolute() and not path.is_symlink() and path.is_file()
        except OSError:
            counts["unreadable"] += 1
            continue
        if not usable:
            counts["unresolved"] += 1
        elif not source:
            counts["unreadable"] += 1
        else:
            resolved.append((item, path, source))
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
def draft_lock(root, action=None):
    fd = os.open(root / ".lock", os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    with os.fdopen(fd, "rb") as lock:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            raise OSError("draft lock is not a regular file")
        try:
            fcntl.flock(fd, fcntl.LOCK_EX if action is None else fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise OSError(f"draft store is busy publishing or cleaning stages. Retry {action}") from error
        yield


@contextlib.contextmanager
def warn_on_failure(action):
    try:
        yield
    except OSError as error:
        print(f"WARNING: skill-drafts: could not {action}: {error}", file=sys.stderr)


@contextlib.contextmanager
def owned_stage(path):
    fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        yield
    finally:
        os.close(fd)


def clean_leftovers(root):
    for path in root.glob(".stage-*"):
        with warn_on_failure("remove stage"), contextlib.suppress(BlockingIOError), owned_stage(path):
            shutil.rmtree(path)
    for name in (PUBLISHED, DROPPED):
        for path in root.glob(ledger_prefix(name) + "*"):
            with warn_on_failure("remove ledger temp"):
                path.unlink()


@contextlib.contextmanager
def draft_stage(root):
    with contextlib.ExitStack() as ownership:
        with draft_lock(root):
            stage = Path(tempfile.mkdtemp(prefix=".stage-", dir=root))
            ownership.enter_context(owned_stage(stage))
        try:
            yield stage
        finally:
            with warn_on_failure("remove stage"):
                shutil.rmtree(stage)


def read_manifest(folder):
    if folder.is_symlink() or not folder.is_dir():
        return None
    try:
        with regular_file(folder / "MANIFEST.json") as manifest:
            return json_object(manifest.read(MANIFEST_LIMIT))
    except (OSError, ValueError):
        return None


def evidence_ids(items):
    return {(item["date"], item["hash"]) for item in items}


def unchanged(destination, candidate, evidence):
    manifest = read_manifest(destination)
    if manifest is None or any(manifest.get(key) != candidate[key] for key in ("name", "scope")):
        return False
    skill = destination / "SKILL.md"
    if not skill.is_file() or skill.is_symlink():
        return False
    try:
        return evidence_ids(manifest.get("evidence", [])) == evidence_ids(evidence)
    except (TypeError, KeyError):
        return False


def optional_lines(path):
    try:
        with regular_file(path) as source:
            return source.read().decode("utf-8").splitlines()
    except FileNotFoundError:
        return []


def ledger_prefix(name):
    return f".{Path(name).stem}-"


def append_to_ledger(root, name, key):
    ledger = root / name
    keys = optional_lines(ledger)
    with tempfile.NamedTemporaryFile(dir=root, prefix=ledger_prefix(name), mode="w", encoding="utf-8", delete=False) as output:
        pending = Path(output.name)
        try:
            output.write("\n".join([*keys, key]) + "\n")
            output.close()
            pending.replace(ledger)
        finally:
            pending.unlink(missing_ok=True)


def current_notes(day):
    with tempfile.TemporaryDirectory() as scratch:
        folder = Path(scratch) / day
        subprocess.run(["/bin/bash", support("vault-notes.sh"), "collect", folder], check=True,
                       stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                       env=dict(os.environ, AUTODREAM_VAULT_DIR="", AUTODREAM_TAGS_FILE=os.devnull))
        return optional_lines(folder / "operator-notes.md")


def installed_skills(folder):
    installed = set()
    inventory = optional_lines(folder / "skills-inventory.txt")
    if not inventory:
        raise ValueError("skills inventory is missing")
    for line in inventory:
        if line.startswith("# skills-inventory.txt unavailable"):
            raise ValueError("skills inventory is unavailable or incomplete")
        if line and not line.startswith("#"):
            listed = line.split("\t", 1)[0].strip()
            installed.update((listed, listed.rsplit(":", 1)[-1]))
    return installed


def declined_keys(notes):
    if not notes:
        raise ValueError("operator notes are missing")
    declined = set()
    expired = False
    for line in notes:
        if line.startswith("## "):
            if line.startswith("## note: ") and line.endswith(" — UNREADABLE"):
                raise ValueError("operator notes are unreadable")
            expired = line.startswith("## Expired in ")
        if not expired:
            match = re.fullmatch(
                r"(?:- \[[^\]]+\] (?:\(expires [^)]+\) )?)?skill candidate (.+) declined",
                line.strip(),
            )
            if match:
                declined.add(match[1])
    return declined


def has_skill(skill_dirs, name):
    return any((folder / name).is_dir() for folder in skill_dirs)


def refusal(root, folder, day, candidate, dropped, skill_dirs):
    name, scope = candidate["name"], candidate["scope"]
    key = draft_key(name, scope)
    installed = installed_skills(folder)
    declined = declined_keys(optional_lines(folder / "operator-notes.md")) | declined_keys(current_notes(day))
    if key in optional_lines(root / PUBLISHED):
        return "published"
    if (scope == "global" and name in installed) or has_skill(skill_dirs, name):
        return "installed"
    if decline_key(name, scope) in declined:
        return "declined"
    if optional_lines(root / DROPPED).count(key) != dropped.count(key):
        return "dropped"
    return None


def repository_skill_dirs(source, session):
    project = subprocess.run(["/bin/bash", "-c", PROJECT_SOURCE, "skill-drafts", BIN / "adapters.sh", source, session],
                             stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    cwd = os.fsdecode(project.stdout).rstrip("\n")
    if project.returncode or not cwd:
        return []
    git = subprocess.run(["git", "-C", cwd, "rev-parse", "--path-format=absolute", "--show-toplevel", "--git-common-dir"],
                         stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    roots = [cwd]
    if git.returncode == 0:
        checkout, common = os.fsdecode(git.stdout).split("\n")[:2]
        roots += [checkout, os.path.dirname(common)]
    return [Path(root, skills) for root in roots for skills in (".agents/skills", ".claude/skills")]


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


def day_evidence(work, path, source, day, windowed):
    normalized = work / "normalized.jsonl"
    subprocess.run(
        ["/bin/bash", "-c", NORMALIZE_SOURCE, "skill-drafts", BIN / "adapters.sh",
         source, path, normalized], check=True, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
    )
    if normalized.is_file():
        path = normalized
    if not windowed:
        return path
    next_day = datetime.date.fromisoformat(day) + datetime.timedelta(days=1)
    window = ["/bin/bash", support("session-window.sh")]
    bounds = subprocess.check_output([*window, "bounds", day, str(next_day)]).decode("ascii").split()
    sliced = work / "day.jsonl"
    result = subprocess.run([*window, "day-file", path, *bounds, sliced], stdin=subprocess.DEVNULL)
    if result.returncode == 1:
        return path
    result.check_returncode()
    if not sliced.is_file() or not sliced.stat().st_size:
        raise OSError("session window produced no evidence")
    return sliced


def fit_transcript(dayfile, slim):
    env = dict(os.environ, AUTODREAM_SLIM_CAP=str(TOTAL_LIMIT), AUTODREAM_SLIM_FULL="0",
               AUTODREAM_SLIM_RESHAPE="1", AUTODREAM_SLIM_TOOLRESULT="600", AUTODREAM_SLIM_THINKING="800")
    command = ["/bin/bash", support("slim-transcript.sh"), dayfile, slim]
    for head, tail, width in SLIM_SHAPES:
        env.update(AUTODREAM_SLIM_HEAD=str(head), AUTODREAM_SLIM_TAIL=str(tail), AUTODREAM_SLIM_MAXLINE=str(width))
        subprocess.run(command, env=env, check=True)
        if slim.stat().st_size >= TOTAL_LIMIT:
            continue
        body, footer, _ = slim.read_bytes().rpartition(b"\n...[autodream slimmed this transcript: ")
        if not footer or not body.strip():
            raise ValueError("slim transcript is empty or incomplete")
        return
    raise ValueError("cannot fit an evidence transcript under 256 KiB")


def slim_evidence(stage, resolved, counts, windowed):
    transcripts = []
    last_error = None
    for item, path, source in resolved:
        slim = stage / f"transcript-{len(transcripts) + 1}.jsonl"
        try:
            with tempfile.TemporaryDirectory(dir=stage.parent) as work:
                dayfile = day_evidence(Path(work), path, source, item["date"], windowed)
                fit_transcript(dayfile, slim)
        except (OSError, ValueError, subprocess.CalledProcessError) as error:
            counts["unreadable"] += 1
            last_error = error
            slim.unlink(missing_ok=True)
            continue
        transcripts.append(dict(item, path=str(slim)))
        if len(transcripts) == 3:
            break
    if not transcripts:
        raise ValueError(f"no usable evidence transcripts: {last_error}")
    return transcripts


def stderr_tail(output):
    size = output.seek(0, os.SEEK_END)
    output.seek(max(0, size - 4 * STDERR_LIMIT))
    tail = output.read(4 * STDERR_LIMIT).decode("utf-8", errors="replace")[-STDERR_LIMIT:]
    return " ".join(tail.splitlines())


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
    work = STATE / "work"
    work.mkdir(exist_ok=True)
    env = dict(os.environ, TMPDIR=str(temporary), TMP=str(temporary), TEMP=str(temporary),
               CLAUDE_CODE_DISABLE_CLAUDE_MDS="1", DISABLE_TELEMETRY="1", DISABLE_ERROR_REPORTING="1")
    text = f"AUTODREAM_SKILL_DRAFT\n{answer}\n{request}\n\n{prompt.read_text(encoding='utf-8')}"
    with tempfile.TemporaryFile(dir=stage.parent) as diagnostic:
        result = subprocess.run(
            [timeout, "--kill-after=5s", f"{seconds}s", *prefix,
             os.environ.get("CLAUDE_BIN", str(HOME / ".local/bin/claude")),
             "--print", "--model", model, "--no-session-persistence", "--tools", "Read", "Write",
             "--disable-slash-commands", "--strict-mcp-config", "--settings", '{"disableAllHooks":true}',
             "--permission-mode", "bypassPermissions"],
            cwd=work, env=env, input=text.encode("utf-8"), stdout=subprocess.DEVNULL, stderr=diagnostic,
        )
        try:
            if result.returncode != 0:
                raise ValueError(f"worker exited with status {result.returncode}")
            return read_answer(answer, candidate["name"])
        except (OSError, ValueError, RecursionError) as error:
            detail = stderr_tail(diagnostic)
            if detail:
                raise ValueError(f"{error}: {detail}") from error
            raise


def syntax_check(file, command, env=None):
    result = subprocess.run(command, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if result.returncode:
        raise ValueError(f"syntax check failed for {file.name} (exit {result.returncode})")


def check_script(file, data, cache):
    shebang = data.split(b"\n", 1)[0] if data.startswith(b"#!") else b""
    if file.suffix in (".sh", ".bash") or re.search(rb"\b(?:ba|da)?sh\b", shebang):
        env = dict(os.environ)
        env.pop("BASH_ENV", None)
        env.pop("ENV", None)
        syntax_check(file, ["/bin/bash", "-n", file], env)
    if file.suffix in (".py", ".pyw") or re.search(rb"\bpython[0-9.]*\b", shebang):
        syntax_check(file, [sys.executable, "-I", "-X", f"pycache_prefix={cache}", "-m", "py_compile", file])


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


def prepare_draft(stage, contents, candidate, evidence, day, model):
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
    manifest = {key: candidate[key] for key in ("name", "trigger", "scope", "steps", "script")}
    manifest.update(evidence=evidence, report_date=day, model=model,
                    drafted_at=datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"))
    (staged / "MANIFEST.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    return staged


def print_summary(counts):
    for key in sorted(counts.keys() - {"written", "skipped", "failed", "candidates"}):
        print(f"skill_drafts_{key}: {counts[key]}")
    fields = " ".join(f"{key}={counts[key]}" for key in ("written", "skipped", "failed", "candidates"))
    print(f"skill_drafts: {fields}")


def skip(counts, reason):
    counts["skipped"] += 1
    counts[reason] += 1


def draft_candidates(root, folder, rows, day, limit, counts, windowed):
    dropped = optional_lines(root / DROPPED)
    model = os.environ.get("AUTODREAM_SKILL_DRAFT_MODEL") or "claude-sonnet-5-5"
    seconds = int(os.environ.get("AUTODREAM_SKILL_DRAFT_TIMEOUT", "600"))
    if seconds < 1:
        raise ValueError("draft timeout must be positive")
    ledgers = {}
    snapshot = os.environ.get("AUTODREAM_SKILL_SESSION_LEDGERS")
    snapshots = None if snapshot is None else {
        key: (work, sources) for key, work, sources in (line.split("\t") for line in snapshot.splitlines())
    }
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
        scope = candidate["scope"]
        skill_dirs = [AGENTS, CLAUDE] if scope == "global" else []
        try:
            reason = refusal(root, folder, day, candidate, dropped, skill_dirs)
            if reason:
                skip(counts, reason)
                continue
            unreadable = counts["unreadable"]
            resolved = resolve_evidence(candidate, ledgers, snapshots, counts)
            if not resolved:
                if counts["unreadable"] > unreadable:
                    raise ValueError("no usable evidence transcripts")
                skip(counts, "no_evidence")
                continue
            if scope != "global":
                skill_dirs = [skills for _, path, source in resolved for skills in repository_skill_dirs(source, path)]
                if has_skill(skill_dirs, name):
                    skip(counts, "installed")
                    continue
            destination = root / draft_key(name, scope)
            with draft_stage(root) as stage:
                worker = stage / "worker"
                worker.mkdir()
                transcripts = slim_evidence(worker, resolved, counts, windowed)
                evidence = [{"date": item["date"], "hash": item["hash"]} for item in transcripts]
                if unchanged(destination, candidate, evidence):
                    skip(counts, "unchanged")
                    continue
                attempts += 1
                if tool is None:
                    tool = confined_tool(confiner)
                prefix = engine_prefix(confiner, tool, worker)
                contents = worker_answer(prefix, worker, candidate, transcripts, model, seconds)
                staged = prepare_draft(stage, contents, candidate, evidence, day, model)
                with draft_lock(root):
                    reason = refusal(root, folder, day, candidate, dropped, skill_dirs)
                    if not reason and unchanged(destination, candidate, evidence):
                        reason = "unchanged"
                    if reason:
                        skip(counts, reason)
                    else:
                        replace_draft(staged, destination)
                        counts["written"] += 1
        except Unconfined:
            counts["failed"] += 1
            raise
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
    windowed = os.environ.get("AUTODREAM_WINDOW") != "0"
    if stats.exists():
        with regular_file(stats) as report_stats:
            lines = report_stats.read().splitlines()
        if any(line.startswith(b"procedures: ") for line in lines):
            print("skill_drafts: unmeasured")
            return
        windowed = windowed and b"session_window: off" not in lines
    try:
        with regular_file(folder / "skill-candidates.jsonl") as records:
            rows = [line for line in records if line.strip()]
    except FileNotFoundError:
        rows = []
    counts = Counter(candidates=len(rows))
    limit = int(os.environ.get("AUTODREAM_SKILL_DRAFTS_MAX", "5"))
    if limit < 0:
        raise ValueError("draft limit must be nonnegative")
    if rows and limit:
        try:
            installed_skills(folder)
            declined_keys(optional_lines(folder / "operator-notes.md"))
            declined_keys(current_notes(day))
        except (OSError, ValueError, subprocess.CalledProcessError) as error:
            print(f"skill-drafts: {error}", file=sys.stderr)
            print("skill_drafts: unmeasured")
            return
    try:
        root = draft_root(create=bool(rows and limit))
        if root.exists():
            with draft_lock(root):
                clean_leftovers(root)
            if rows and limit:
                draft_candidates(root, folder, rows, day, limit, counts, windowed)
    except Unconfined as error:
        print(f"skill-drafts: {error}", file=sys.stderr)
        print_summary(counts)
        print("skill_drafts: unconfined")
        return
    except OSError as error:
        print(f"skill-drafts: {error}", file=sys.stderr)
        counts["failed"] += max(0, min(limit, len(rows)) - counts["written"] - counts["failed"])
    print_summary(counts)


def list_drafts():
    root = draft_root()
    if not root.exists():
        return
    published = set(optional_lines(root / PUBLISHED))
    for folder in sorted(root.iterdir()):
        if folder.name in published or not valid_draft_key(folder.name):
            continue
        manifest = read_manifest(folder)
        skill = folder / "SKILL.md"
        if not manifest or skill.is_symlink() or not skill.is_file():
            continue
        name, scope = manifest.get("name"), manifest.get("scope")
        if not valid_name(name) or not valid_scope(scope) or draft_key(name, scope) != folder.name:
            continue
        day, trigger = manifest.get("report_date"), manifest.get("trigger")
        if valid_date(day) and isinstance(trigger, str):
            print(f"{folder.name}\t{day}\t{' '.join(trigger.split())}\t{scope}")


def retire_draft(key, action):
    publishing = action == "--published"
    root = draft_root(create=publishing)
    if not root.exists():
        return
    with draft_lock(root, action=action):
        target = root / key
        if target.is_symlink() or (target.exists() and not target.is_dir()):
            raise OSError("refusing to retire a symlink or a non-directory")
        if not publishing:
            append_to_ledger(root, DROPPED, key)
        elif key not in optional_lines(root / PUBLISHED):
            append_to_ledger(root, PUBLISHED, key)
        if target.exists():
            shutil.rmtree(target)


def main(args):
    os.umask(0o077)
    try:
        if args == ["--list"]:
            list_drafts()
        elif len(args) == 2 and args[0] in ("--drop", "--published") and valid_draft_key(args[1]):
            retire_draft(args[1], args[0])
        elif len(args) == 1 and valid_date(args[0]):
            build(args[0])
        else:
            print("usage: skill-drafts.sh DATE | --list | --drop DRAFT_KEY | --published DRAFT_KEY", file=sys.stderr)
            return 2
    except (OSError, ValueError) as error:
        print(f"skill-drafts: {error}", file=sys.stderr)
        return 2 if args and args[0].startswith("--") else 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
