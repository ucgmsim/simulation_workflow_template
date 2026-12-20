"""Fail if flow.cylc or a site file uses Jinja2 beyond substitution.

    python etc/check_jinja.py flow.cylc site/*.cylc

The flow is meant to read as the jobs it runs: no branches, loops, macros or
defaults, so that what a task does doesn't hide behind settings. Allowed are
comments, `{{ ... }}` substitutions without an inline `if`, and the
statements `set` (with its `endset`) and `include`. Everything that differs
between clusters goes in site/<site>.cylc instead of an `if`.
"""

import re
import sys
from pathlib import Path

ALLOWED_STATEMENTS = {"set", "endset", "include"}
STATEMENT = re.compile(r"{%-?\s*(\w+)(.*?)-?%}", re.DOTALL)
EXPRESSION = re.compile(r"{{-?(.*?)-?}}", re.DOTALL)
COMMENT = re.compile(r"{#.*?#}", re.DOTALL)
# Filters that hide a value behind a setting, or the flow behind a test.
FORBIDDEN_IN_EXPRESSIONS = re.compile(r"\bif\b|\|\s*default\b|\braise\b")


def problems(text: str) -> list[str]:
    """Every use of Jinja2 beyond substitution in a file's text.

    Parameters
    ----------
    text : str
        The file's text.

    Returns
    -------
    list[str]
        One message for each, with its line number.
    """
    text = COMMENT.sub(lambda m: "\n" * m.group(0).count("\n"), text)
    found = []
    for match in STATEMENT.finditer(text):
        line = text.count("\n", 0, match.start()) + 1
        tag, rest = match.group(1), match.group(2)
        if tag not in ALLOWED_STATEMENTS:
            found.append(f"line {line}: `{{% {tag} %}}` is not allowed")
        elif FORBIDDEN_IN_EXPRESSIONS.search(rest):
            found.append(f"line {line}: `{{% {tag} %}}` with an inline if, default or raise")
    for match in EXPRESSION.finditer(text):
        if FORBIDDEN_IN_EXPRESSIONS.search(match.group(1)):
            line = text.count("\n", 0, match.start()) + 1
            found.append(f"line {line}: `{{{{ ... }}}}` with an inline if, default or raise")
    return found


def main() -> None:
    """Check each file named on the command line."""
    failed = False
    for path in map(Path, sys.argv[1:]):
        for problem in problems(path.read_text()):
            print(f"{path}: {problem}", file=sys.stderr)
            failed = True
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
