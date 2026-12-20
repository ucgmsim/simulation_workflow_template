"""flow.cylc and the site files: substitution-only Jinja2, and sites kept in step."""

import re
from pathlib import Path

import pytest
from check_jinja import problems
from cylc.flow.config import WorkflowConfig
from cylc.flow.scripts.validate import ValidateOptions
from cylc.flow.templatevars import load_template_vars

ROOT = Path(__file__).resolve().parent.parent
SITES = ["cascade", "nesi"]
# The shell functions flow.cylc calls and each site must define.
SITE_FUNCTIONS = {
    "size_sw4": ["sw4_broadcast"],
    "sw4": ["sw4_launch"],
    "record_sw4": ["sw4_job_queued", "sw4_accounting"],
}
# A part-node job's cores: PBS's select ncpus, or Slurm's per-task CPUs (or
# SW4's tasks).
CORES = re.compile(r"ncpus=\d+")


@pytest.fixture(scope="module", params=SITES)
def config(request, tmp_path_factory, monkeypatch_module) -> tuple[str, WorkflowConfig]:
    """The example set's workflow, as validated against etc/global.cylc.example, on each site."""
    conf = tmp_path_factory.mktemp("conf")
    (conf / "global.cylc").write_text((ROOT / "etc/global.cylc.example").read_text())
    monkeypatch_module.setenv("CYLC_CONF_PATH", str(conf))
    template_vars = load_template_vars(
        [
            f'SITE="{request.param}"',
            'NAME="check"',
            'UPLOAD_URL="check:"',
            'SET="example"',
            'CONTAINER_URL="https://example.org/runner.sif"',
            'CONTAINER_SHA256="0"',
        ]
    )
    return request.param, WorkflowConfig("test", str(ROOT / "flow.cylc"), ValidateOptions(), template_vars)


@pytest.fixture(scope="module")
def monkeypatch_module():
    """A module-scoped monkeypatch."""
    with pytest.MonkeyPatch.context() as patch:
        yield patch


@pytest.mark.parametrize("path", ["flow.cylc", *(f"site/{site}.cylc" for site in SITES)])
def test_jinja_is_substitution_only(path: str) -> None:
    assert problems((ROOT / path).read_text()) == []


@pytest.mark.parametrize(
    "text",
    [
        "{% if SITE == 'nesi' %}x{% endif %}",
        "{% for e in EVENTS %}{{ e }}{% endfor %}",
        "{% macro m() %}{% endmacro %}",
        "{% set X = X | default(1) %}",
        "{{ 'a' if SITE else 'b' }}",
        "{{ raise('no') }}",
    ],
)
def test_jinja_branches_are_refused(text: str) -> None:
    assert problems(text)


def test_jinja_allows_set_include_and_comments() -> None:
    text = '{# {% if x %} in a comment #}{% set A = 1 %}{% include "site/" ~ SITE ~ ".cylc" %}{{ A }}'
    assert problems(text) == []


def test_every_batch_task_asks_for_cores(config: tuple[str, WorkflowConfig]) -> None:
    site, workflow = config
    missing = []
    for name, task in workflow.taskdefs.items():
        rtconfig = task.rtconfig
        if rtconfig["platform"] == "localhost":
            continue
        directives = rtconfig["directives"]
        if not (CORES.search(directives.get("-l", "")) or "--cpus-per-task" in directives):
            missing.append(name)
    assert missing == [], f"{site}: no cores asked for by {missing}"


def test_site_defines_the_functions_the_flow_calls(config: tuple[str, WorkflowConfig]) -> None:
    site, workflow = config
    for task, functions in SITE_FUNCTIONS.items():
        pre_script = workflow.taskdefs[task].rtconfig["pre-script"] or ""
        for function in functions:
            assert re.search(rf"^\s*{function}\(\)", pre_script, re.MULTILINE), f"{site}: {task} has no {function}()"


def test_scheduler_host_tasks_stay_local(config: tuple[str, WorkflowConfig]) -> None:
    _, workflow = config
    for task in ["start", "size_sw4", "derive_lf_realisation", "record_sw4"]:
        assert workflow.taskdefs[task].rtconfig["platform"] == "localhost"
