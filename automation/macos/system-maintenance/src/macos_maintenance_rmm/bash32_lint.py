"""Bash 3.2 compatibility and macOS/Datto RMM safety linter."""

from __future__ import annotations

import json
import re
import shlex
import shutil
import subprocess
from collections import deque
from dataclasses import dataclass
from pathlib import Path

__all__ = [
    "LintError",
    "is_shellcheck_available",
    "lint_all",
    "lint_content",
    "lint_file",
    "run_shellcheck",
]


@dataclass(frozen=True)
class LintError:
    """Represents a single Bash 3.2 compatibility or safety violation."""

    file: str
    line: int
    rule: str
    message: str

    def __str__(self) -> str:
        return f"{self.file}:{self.line}: [{self.rule}] {self.message}"


@dataclass
class _HeredocSpec:
    delimiter: str
    strip_tabs: bool
    quoted: bool
    is_comment: bool


_CMD_PREFIX_RE = (
    r"(?:^\s*|[;&|({]\s*|\b(?:then|do|else|elif)\s+|!\s+)"
)

_ASSOC_ARRAY_RE = re.compile(
    rf"{_CMD_PREFIX_RE}(?:declare|typeset|local)(?:\s+-[a-zA-Z]+)*\s+-[a-zA-Z]*A[a-zA-Z]*(?=\s|$|;|&|\|)"
)
_NAMEREF_RE = re.compile(
    rf"{_CMD_PREFIX_RE}(?:declare|typeset|local)(?:\s+-[a-zA-Z]+)*\s+-[a-zA-Z]*n[a-zA-Z]*(?=\s|$|;|&|\|)"
)
_MAPFILE_RE = re.compile(
    rf"{_CMD_PREFIX_RE}(?:mapfile|readarray)(?=\s|$|;|&|\||<|\()"
)
_CASE_MOD_RE = re.compile(
    r"(?<!\\)(?:\\\\)*\$\{(?:[A-Za-z_][A-Za-z0-9_]*|[0-9]+|[*@])"
    r"(?:\[[^\]\n]+\])?(?:,,?|\^\^?)[^}\n]*\}"
)
_REDIR_PIPE_AMP_RE = re.compile(r"(?<!\\)(?:^|[^|])\|&")
_REDIR_AMP_APPEND_RE = re.compile(r"(?<!\\)(?:^|[^>&])&>>")
_CASE_TERM_RE = re.compile(r";;&|(?<!;);&")
_WAIT_N_RE = re.compile(rf"{_CMD_PREFIX_RE}wait\s+-n(?=\s|$|;|&|\|)")
_SHOPT_GLOBSTAR_RE = re.compile(
    rf"{_CMD_PREFIX_RE}shopt\s+-[a-zA-Z]*s[a-zA-Z]*\b[^\n;#|&]*\bglobstar\b"
)
_EPOCH_UNQUOTED_RE = re.compile(r"\bEPOCH(?:SECONDS|REALTIME)\b")
_EPOCH_EXPANDED_RE = re.compile(
    r"(?<!\\)(?:\\\\)*\$\{?EPOCH(?:SECONDS|REALTIME)\b"
)
_NEG_ARRAY_EXP_RE = re.compile(
    r"(?<!\\)(?:\\\\)*\$\{#?[A-Za-z_][A-Za-z0-9_]*\[\s*-\s*"
    r"(?:[0-9]+|\$?[A-Za-z_][A-Za-z0-9_]*)\s*\]\}"
)
_NEG_ARRAY_ASSIGN_RE = re.compile(
    r"(?:^|[\s;|&({])[A-Za-z_][A-Za-z0-9_]*\[\s*-\s*[0-9]+\s*\]="
)
_CUSTOM1_UDF_RE = re.compile(r"""\bname\s*=\s*(?:\\?["'])Custom1(?:\\?["'])""")
_HEREDOC_START_RE = re.compile(
    r"""<<(-?)\s*(?:(['"])([^'"]+)\2|\\([A-Za-z0-9_.-]+)|([A-Za-z0-9_.-]+))"""
)
_BASH_SYNTAX_LINE_RE = re.compile(r":\s*line\s+(\d+):\s*(.+)$")

_COMMENT_BOUNDARY_CHARS = frozenset(" \t;&|(")
_KEYWORD_BOUNDARY_CHARS = frozenset(" \t;&|({")
_CMD_SEPARATORS = frozenset(";&|")


@dataclass
class _LineViews:
    unquoted_code: str
    expandable_text: str
    non_comment_text: str
    raw_for_commands: str


@dataclass
class _CmdSubState:
    paren_depth: int = 0
    in_case: bool = False


class _BashScanner:
    """Line-by-line Bash scanner tracking quotes, command substitutions, heredocs, and comments."""

    def __init__(self) -> None:
        # Stack items: "SQ", "ANSI", "DQ", or _CmdSubState
        self.stack: list[str | _CmdSubState] = []
        self.heredoc_queue: deque[_HeredocSpec] = deque()

    def scan_line(self, raw_line: str) -> tuple[_LineViews, bool, bool]:
        """Scan one line.

        Returns `(views, skip_all, in_unquoted_heredoc)`.
        """
        if self.heredoc_queue:
            spec = self.heredoc_queue[0]
            candidate = raw_line.lstrip("\t") if spec.strip_tabs else raw_line
            if candidate == spec.delimiter:
                self.heredoc_queue.popleft()
                return _LineViews("", "", "", ""), True, False
            if spec.is_comment or spec.quoted:
                return _LineViews("", "", "", ""), True, False
            return _LineViews("", raw_line, raw_line, ""), False, True

        unquoted_chars: list[str] = []
        expandable_chars: list[str] = []
        non_comment_chars: list[str] = []
        raw_cmd_chars: list[str] = []

        cmd_prefix_seen = ""
        arith_depth = 0
        cond_depth = 0
        n = len(raw_line)
        i = 0

        while i < n:
            ch = raw_line[i]
            top = self.stack[-1] if self.stack else None

            if top == "SQ":
                non_comment_chars.append(ch)
                raw_cmd_chars.append(ch)
                if ch == "'":
                    self.stack.pop()
                    if not self.stack or isinstance(self.stack[-1], _CmdSubState):
                        unquoted_chars.append("'")
                i += 1
                continue

            if top == "ANSI":
                non_comment_chars.append(ch)
                raw_cmd_chars.append(ch)
                if ch == "\\" and i + 1 < n:
                    non_comment_chars.append(raw_line[i + 1])
                    raw_cmd_chars.append(raw_line[i + 1])
                    i += 2
                    continue
                if ch == "'":
                    self.stack.pop()
                    if not self.stack or isinstance(self.stack[-1], _CmdSubState):
                        unquoted_chars.append("'")
                i += 1
                continue

            if top == "DQ":
                non_comment_chars.append(ch)
                expandable_chars.append(ch)
                raw_cmd_chars.append(ch)
                if ch == "\\" and i + 1 < n:
                    nxt = raw_line[i + 1]
                    non_comment_chars.append(nxt)
                    expandable_chars.append(nxt)
                    raw_cmd_chars.append(nxt)
                    i += 2
                    continue
                if raw_line.startswith("$(", i) and not raw_line.startswith("$((", i):
                    self.stack.append(_CmdSubState())
                    unquoted_chars.extend(("$", "("))
                    expandable_chars.append("(")
                    non_comment_chars.append("(")
                    raw_cmd_chars.append("(")
                    i += 2
                    continue
                if ch == '"':
                    self.stack.pop()
                    if not self.stack or isinstance(self.stack[-1], _CmdSubState):
                        unquoted_chars.append('"')
                i += 1
                continue

            # Unquoted state (either top-level or inside _CmdSubState)
            if ch == "\\" and i + 1 < n:
                nxt = raw_line[i + 1]
                unquoted_chars.extend((ch, nxt))
                expandable_chars.extend((ch, nxt))
                non_comment_chars.extend((ch, nxt))
                raw_cmd_chars.extend((ch, nxt))
                i += 2
                continue

            if ch == "#":
                prev = raw_line[i - 1] if i > 0 else " "
                if i == 0 or prev in _COMMENT_BOUNDARY_CHARS:
                    break

            if ch == "$" and i + 1 < n and raw_line[i + 1] == "'":
                self.stack.append("ANSI")
                unquoted_chars.append("'")
                non_comment_chars.extend(("$", "'"))
                raw_cmd_chars.extend(("$", "'"))
                i += 2
                continue

            if ch == "'":
                self.stack.append("SQ")
                unquoted_chars.append("'")
                non_comment_chars.append("'")
                raw_cmd_chars.append("'")
                i += 1
                continue

            if ch == '"':
                self.stack.append("DQ")
                unquoted_chars.append('"')
                expandable_chars.append('"')
                non_comment_chars.append('"')
                raw_cmd_chars.append('"')
                i += 1
                continue

            if raw_line.startswith("$((", i):
                arith_depth += 1
                unquoted_chars.extend(("$", "(", "("))
                expandable_chars.extend(("$", "(", "("))
                non_comment_chars.extend(("$", "(", "("))
                raw_cmd_chars.extend(("$", "(", "("))
                i += 3
                continue
            if raw_line.startswith("((", i):
                arith_depth += 1
                unquoted_chars.extend(("(", "("))
                expandable_chars.extend(("(", "("))
                non_comment_chars.extend(("(", "("))
                raw_cmd_chars.extend(("(", "("))
                i += 2
                continue
            if arith_depth > 0 and raw_line.startswith("))", i):
                arith_depth -= 1
                unquoted_chars.extend((")", ")"))
                expandable_chars.extend((")", ")"))
                non_comment_chars.extend((")", ")"))
                raw_cmd_chars.extend((")", ")"))
                i += 2
                continue

            if isinstance(top, _CmdSubState):
                if ch == "(":
                    top.paren_depth += 1
                elif ch == ")":
                    if top.paren_depth > 0:
                        top.paren_depth -= 1
                    elif not top.in_case:
                        self.stack.pop()
                        unquoted_chars.append(ch)
                        expandable_chars.append(ch)
                        non_comment_chars.append(ch)
                        raw_cmd_chars.append(ch)
                        i += 1
                        continue
                elif raw_line[i:].startswith("case") and (
                    i == 0 or raw_line[i - 1] in _KEYWORD_BOUNDARY_CHARS
                ):
                    if i + 4 == n or raw_line[i + 4] in _KEYWORD_BOUNDARY_CHARS:
                        top.in_case = True
                elif top.in_case and raw_line[i:].startswith("esac") and (
                    i == 0 or raw_line[i - 1] in _KEYWORD_BOUNDARY_CHARS
                ):
                    if i + 4 == n or raw_line[i + 4] in _KEYWORD_BOUNDARY_CHARS:
                        top.in_case = False

            if raw_line.startswith("[[", i) and (
                i == 0 or raw_line[i - 1] in _KEYWORD_BOUNDARY_CHARS
            ):
                cond_depth += 1
            elif cond_depth > 0 and raw_line.startswith("]]", i):
                cond_depth -= 1

            # Check heredoc operator `<<` (not `<<<` here-string) outside (( )) and [[ ]]
            if (
                arith_depth == 0
                and cond_depth == 0
                and raw_line.startswith("<<", i)
                and not raw_line.startswith("<<<", i)
            ):
                match = _HEREDOC_START_RE.match(raw_line, i)
                if match:
                    strip_tabs = match.group(1) == "-"
                    quoted = bool(match.group(2)) or match.group(4) is not None
                    delim = match.group(3) or match.group(4) or match.group(5) or ""
                    is_colon_comment = cmd_prefix_seen.strip() == ":"
                    self.heredoc_queue.append(
                        _HeredocSpec(
                            delimiter=delim,
                            strip_tabs=strip_tabs,
                            quoted=quoted,
                            is_comment=is_colon_comment,
                        )
                    )
                    seg = raw_line[i : match.end()]
                    unquoted_chars.append(seg)
                    expandable_chars.append(seg)
                    non_comment_chars.append(seg)
                    raw_cmd_chars.append(seg)
                    i = match.end()
                    continue

            cmd_prefix_seen += ch
            unquoted_chars.append(ch)
            expandable_chars.append(ch)
            non_comment_chars.append(ch)
            raw_cmd_chars.append(ch)
            i += 1

        views = _LineViews(
            unquoted_code="".join(unquoted_chars),
            expandable_text="".join(expandable_chars),
            non_comment_text="".join(non_comment_chars),
            raw_for_commands="".join(raw_cmd_chars),
        )
        return views, False, False


def _split_command_segments(text: str) -> list[str]:
    """Split line into command segments and extract nested `$(...)` command bodies."""
    segments: list[str] = []
    current: list[str] = []
    in_sq = False
    in_dq = False
    cmd_sub_indices: list[int] = []
    paren_depth = 0
    brace_depth = 0
    i = 0
    n = len(text)

    while i < n:
        ch = text[i]
        if in_sq:
            current.append(ch)
            if ch == "'":
                in_sq = False
            i += 1
            continue
        if in_dq:
            current.append(ch)
            if ch == "\\" and i + 1 < n:
                current.append(text[i + 1])
                i += 2
                continue
            if text.startswith("$(", i) and not text.startswith("$((", i):
                cmd_sub_indices.append(len(current) + 1)
                current.append("(")
                paren_depth += 1
                i += 2
                continue
            if ch == '"':
                in_dq = False
            i += 1
            continue

        if ch == "\\" and i + 1 < n:
            current.extend((ch, text[i + 1]))
            i += 2
            continue
        if ch == "'":
            in_sq = True
            current.append(ch)
            i += 1
            continue
        if ch == '"':
            in_dq = True
            current.append(ch)
            i += 1
            continue

        if text.startswith("$(", i) and not text.startswith("$((", i):
            current.extend(("$", "("))
            cmd_sub_indices.append(len(current))
            paren_depth += 1
            i += 2
            continue
        if text.startswith("${", i):
            current.extend(("$", "{"))
            brace_depth += 1
            i += 2
            continue
        if ch == "(" and paren_depth == 0 and brace_depth == 0:
            segments.append("".join(current))
            current = []
            i += 1
            continue
        if ch == "(":
            paren_depth += 1
            current.append(ch)
            i += 1
            continue
        if ch == ")" and paren_depth > 0:
            paren_depth -= 1
            if cmd_sub_indices and paren_depth == 0:
                start_idx = cmd_sub_indices.pop()
                inner = "".join(current[start_idx:])
                if inner.strip():
                    segments.extend(_split_command_segments(inner))
            current.append(ch)
            i += 1
            continue
        if ch == "{" and brace_depth == 0:
            segments.append("".join(current))
            current = []
            i += 1
            continue
        if ch == "}" and brace_depth > 0:
            brace_depth -= 1
            current.append(ch)
            i += 1
            continue

        if ch in _CMD_SEPARATORS and paren_depth == 0 and brace_depth == 0:
            segments.append("".join(current))
            current = []
            if i + 1 < n and text[i + 1] == ch:
                i += 2
            else:
                i += 1
            continue

        current.append(ch)
        i += 1

    if current:
        segments.append("".join(current))
    return segments


def _tokenize_segment(segment: str) -> list[tuple[str, bool]]:
    """Split a command segment into `(token, was_quoted)` pairs."""
    lexer = shlex.shlex(segment, posix=False)
    lexer.whitespace_split = True
    lexer.commenters = ""
    try:
        raw_tokens = list(lexer)
    except ValueError:
        raw_tokens = segment.split()

    result: list[tuple[str, bool]] = []
    for tok in raw_tokens:
        if len(tok) >= 2 and (
            (tok[0] == '"' and tok[-1] == '"') or (tok[0] == "'" and tok[-1] == "'")
        ):
            result.append((tok[1:-1], True))
        else:
            result.append((tok, False))
    return result


def _strip_leading_wrappers(tokens: list[tuple[str, bool]]) -> list[tuple[str, bool]]:
    """Strip shell control keywords, env assignments, and simple wrappers."""
    idx = 0
    while idx < len(tokens):
        word, quoted = tokens[idx]
        if not quoted and word in {
            "if",
            "then",
            "do",
            "else",
            "elif",
            "while",
            "until",
            "!",
            "sudo",
            "command",
            "nohup",
            "time",
        }:
            idx += 1
            continue
        if not quoted and "=" in word and re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", word):
            idx += 1
            continue
        break
    return tokens[idx:]


def _check_unsafe_commands(
    raw_for_commands: str, filename: str, line_no: int
) -> list[LintError]:
    errors: list[LintError] = []
    for seg in _split_command_segments(raw_for_commands):
        tokens = _strip_leading_wrappers(_tokenize_segment(seg))
        if not tokens:
            continue
        cmd_word, cmd_quoted = tokens[0]
        args = tokens[1:]

        # 1. Literal root wipe: `rm -rf /`
        if not cmd_quoted and (cmd_word == "rm" or cmd_word.endswith("/rm")):
            has_recursive = False
            has_force = False
            past_double_dash = False
            targets: list[str] = []
            for arg, arg_quoted in args:
                if not past_double_dash and not arg_quoted and arg == "--":
                    past_double_dash = True
                    continue
                if not past_double_dash and not arg_quoted and arg.startswith("-"):
                    if arg.startswith("--"):
                        if arg == "--recursive":
                            has_recursive = True
                        elif arg == "--force":
                            has_force = True
                    else:
                        flags = arg[1:]
                        if "r" in flags or "R" in flags:
                            has_recursive = True
                        if "f" in flags:
                            has_force = True
                    continue
                targets.append(arg)
            if has_recursive and has_force and any(t in {"/", "/*", "//"} for t in targets):
                errors.append(
                    LintError(
                        file=filename,
                        line=line_no,
                        rule="unsafe-rm-root",
                        message="Refusing literal `rm -rf /` root wipe without variable/guard",
                    )
                )

        # 2. `lsregister -kill` (removed in macOS 26 Tahoe)
        if "lsregister" in cmd_word.lower() and any(
            not arg_quoted and arg == "-kill" for arg, arg_quoted in args
        ):
            errors.append(
                LintError(
                    file=filename,
                    line=line_no,
                    rule="macos26-removed-lsregister-kill",
                    message="`lsregister -kill` was removed in macOS 26 Tahoe",
                )
            )

        # 3. `eval` on variable expansion
        if not cmd_quoted and cmd_word == "eval" and args:
            if any(re.search(r"\$(?:[A-Za-z_@{(*?!0-9]|\\\$)", arg) for arg, _ in args):
                errors.append(
                    LintError(
                        file=filename,
                        line=line_no,
                        rule="unsafe-eval",
                        message="Unsafe `eval` on variable/command expansion",
                    )
                )

    return errors


def lint_content(text: str, filename: str = "<memory>") -> list[LintError]:
    """Lint Bash script content for Bash 3.2 compatibility and safety hazards."""
    errors: list[LintError] = []
    scanner = _BashScanner()

    for line_no, raw_line in enumerate(text.splitlines(), start=1):
        views, skip_all, in_unquoted_heredoc = scanner.scan_line(raw_line)
        if skip_all:
            continue

        # Check hardcoded writes to reserved Custom1 UDF across non-comment lines/heredocs.
        if _CUSTOM1_UDF_RE.search(views.non_comment_text):
            errors.append(
                LintError(
                    file=filename,
                    line=line_no,
                    rule="datto-reserved-udf-custom1",
                    message=(
                        "Hardcoded write to UDF Custom1 is forbidden "
                        "(reserved by Datto Ransomware Detection)"
                    ),
                )
            )

        # Expandable checks apply to unquoted code, double-quoted strings, and unquoted heredocs.
        if _CASE_MOD_RE.search(views.expandable_text):
            errors.append(
                LintError(
                    file=filename,
                    line=line_no,
                    rule="bash4-case-modification",
                    message="Case-modification expansion (${var,,}/${var^^}) requires Bash 4+",
                )
            )

        if _NEG_ARRAY_EXP_RE.search(views.expandable_text) or _NEG_ARRAY_ASSIGN_RE.search(
            views.unquoted_code
        ):
            errors.append(
                LintError(
                    file=filename,
                    line=line_no,
                    rule="bash4-negative-array-index",
                    message="Negative array indexing (${arr[-1]}) requires Bash 4.2+",
                )
            )

        if _EPOCH_UNQUOTED_RE.search(views.unquoted_code) or _EPOCH_EXPANDED_RE.search(
            views.expandable_text
        ):
            errors.append(
                LintError(
                    file=filename,
                    line=line_no,
                    rule="bash5-epoch-var",
                    message="EPOCHSECONDS/EPOCHREALTIME require Bash 5+",
                )
            )

        if in_unquoted_heredoc:
            continue

        code = views.unquoted_code
        if not code.strip():
            continue

        if _ASSOC_ARRAY_RE.search(code):
            errors.append(
                LintError(
                    file=filename,
                    line=line_no,
                    rule="bash4-associative-array",
                    message="Associative arrays (declare -A / typeset -A) require Bash 4+",
                )
            )

        if _NAMEREF_RE.search(code):
            errors.append(
                LintError(
                    file=filename,
                    line=line_no,
                    rule="bash4-nameref",
                    message="Namerefs (declare -n / local -n / typeset -n) require Bash 4.3+",
                )
            )

        if _MAPFILE_RE.search(code):
            errors.append(
                LintError(
                    file=filename,
                    line=line_no,
                    rule="bash4-mapfile",
                    message="`mapfile`/`readarray` builtin requires Bash 4+",
                )
            )

        if _REDIR_PIPE_AMP_RE.search(code) or _REDIR_AMP_APPEND_RE.search(code):
            errors.append(
                LintError(
                    file=filename,
                    line=line_no,
                    rule="bash4-redirection",
                    message=(
                        "`|&` and `&>>` redirections require Bash 4+ "
                        "(use `2>&1` / `>> file 2>&1`)"
                    ),
                )
            )

        if _CASE_TERM_RE.search(code):
            errors.append(
                LintError(
                    file=filename,
                    line=line_no,
                    rule="bash4-case-terminator",
                    message="`;&` and `;;&` case terminators require Bash 4+",
                )
            )

        if _WAIT_N_RE.search(code):
            errors.append(
                LintError(
                    file=filename,
                    line=line_no,
                    rule="bash4-wait-n",
                    message="`wait -n` requires Bash 4.3+",
                )
            )

        if _SHOPT_GLOBSTAR_RE.search(code):
            errors.append(
                LintError(
                    file=filename,
                    line=line_no,
                    rule="bash4-globstar",
                    message="`shopt -s globstar` requires Bash 4+",
                )
            )

        errors.extend(_check_unsafe_commands(views.raw_for_commands, filename, line_no))

    return errors


def is_shellcheck_available() -> bool:
    """Return True if `shellcheck` is available on PATH."""
    return shutil.which("shellcheck") is not None


def run_shellcheck(path: Path) -> list[LintError]:
    """Run `shellcheck` if installed; return an empty list when unavailable."""
    exe = shutil.which("shellcheck")
    if exe is None:
        return []

    proc = subprocess.run(
        [exe, "-f", "json", "-s", "bash", str(path)],
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode == 0 or not proc.stdout.strip():
        return []

    try:
        items = json.loads(proc.stdout)
    except json.JSONDecodeError:
        return []

    errors: list[LintError] = []
    for item in items:
        errors.append(
            LintError(
                file=str(path),
                line=int(item.get("line", 1)),
                rule=f"SC{item.get('code', '0000')}",
                message=str(item.get("message", "shellcheck warning")),
            )
        )
    return errors


def lint_file(path: Path, *, include_shellcheck: bool = False) -> list[LintError]:
    """Lint a shell file for Bash 3.2 compatibility, safety rules, and `bash -n` syntax."""
    text = path.read_text(encoding="utf-8")
    errors = lint_content(text, filename=str(path))

    proc = subprocess.run(
        ["bash", "-n", str(path)],
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode != 0:
        stderr_lines = [line.strip() for line in proc.stderr.splitlines() if line.strip()]
        if not stderr_lines:
            errors.append(
                LintError(
                    file=str(path),
                    line=1,
                    rule="bash-syntax",
                    message="bash -n failed with non-zero exit code",
                )
            )
        else:
            for err_line in stderr_lines:
                match = _BASH_SYNTAX_LINE_RE.search(err_line)
                if match:
                    line_no = int(match.group(1))
                    msg = match.group(2).strip()
                else:
                    line_no = 1
                    msg = err_line
                errors.append(
                    LintError(
                        file=str(path),
                        line=line_no,
                        rule="bash-syntax",
                        message=msg,
                    )
                )

    if include_shellcheck:
        errors.extend(run_shellcheck(path))

    return errors


def lint_all(project_dir: Path, *, include_shellcheck: bool = False) -> list[LintError]:
    """Lint all `src/shell/*.sh` modules and generated `dist/*.sh` bundles if present."""
    errors: list[LintError] = []
    shell_dir = project_dir / "src" / "shell"
    targets: list[Path] = sorted(shell_dir.glob("*.sh")) if shell_dir.is_dir() else []

    for bundle_name in (
        "datto-rmm-macos-maintenance.sh",
        "datto-rmm-macos-maintenance.compact.sh",
    ):
        dist_bundle = project_dir / "dist" / bundle_name
        if dist_bundle.is_file():
            targets.append(dist_bundle)

    for target in targets:
        errors.extend(lint_file(target, include_shellcheck=include_shellcheck))

    return errors
