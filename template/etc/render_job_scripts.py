"""Render the job script of every task in flow.cylc, for shellcheck.

Cylc wraps each task's scripts and environment in a generated bash job file.
Checking the script items on their own misses the environment they run in, so
this builds every task's job file the way the scheduler does at submission,
with Cylc's own JobFileWriter, and leaves them in a directory for shellcheck:

    python etc/render_job_scripts.py --set "STUB=True" --output jobs/
    shellcheck jobs/*.sh

Settings are given as for `cylc validate --set`. A task whose platform is not
defined in global.cylc gets the localhost platform, so the directives of a
batch system may be missing but the scripts are as they would run.

The job file defines the task's scripts as functions that Cylc's job.sh, sourced
at the end, sets up and calls. shellcheck can't see into job.sh, so each file
also gets what shellcheck would learn from it: the `set -euo pipefail` the
functions run under, and directives for what job.sh reads or calls.
"""

import argparse
from pathlib import Path

from cylc.flow.config import WorkflowConfig
from cylc.flow.exceptions import PlatformLookupError
from cylc.flow.job_file import JobFileWriter
from cylc.flow.platforms import get_platform, platform_from_name
from cylc.flow.scripts.validate import ValidateOptions
from cylc.flow.taskdef import TaskDef
from cylc.flow.templatevars import load_template_vars

WORKFLOW = "check"

# (anchor in the job file, text to put before it) for what job.sh tells
# shellcheck. A directive before the first command covers the whole file.
SHELLCHECK_ANNOTATIONS = [
    (
        "\n#\n# ++++ THIS IS A CYLC JOB SCRIPT ++++",
        # The functions run by name from job.sh: shellcheck counts a function
        # defined in one (e.g. a helper in pre-script) as never invoked.
        "\n# shellcheck disable=SC2329",
    ),
    ("\nCYLC_FAIL_SIGNALS=", "\nset -euo pipefail  # As job.sh runs the functions."),
    ("\nCYLC_FAIL_SIGNALS=", "\n# shellcheck disable=SC2034  # job.sh traps them."),
    ('\n. "${CYLC_RUN_DIR}/', "\n# shellcheck source=/dev/null"),
]


def job_conf(task: TaskDef, cycle_point: str, job_d: str) -> dict:
    """Return the job config the scheduler would write a task's job file from.

    Parameters
    ----------
    task : TaskDef
        The task, with its runtime config after inheritance.
    cycle_point : str
        The cycle point to name the job by.
    job_d : str
        The job's log directory, relative to the workflow's log/job.

    Returns
    -------
    dict
        The fields of ``TaskJobManager.get_job_conf``.
    """
    rtconfig = task.rtconfig
    try:
        platform = get_platform(rtconfig)
    except PlatformLookupError:
        platform = platform_from_name()
    if platform is None:
        platform = platform_from_name()
    return {
        "job_runner_name": platform["job runner"],
        "job_runner_command_template": platform["job runner command template"],
        "dependencies": [],
        "directives": {**platform["directives"], **rtconfig["directives"]},
        "environment": rtconfig["environment"],
        "execution_time_limit": rtconfig["execution time limit"],
        "platform": platform,
        "init-script": rtconfig["init-script"],
        "env-script": rtconfig["env-script"],
        "err-script": rtconfig["err-script"],
        "pre-script": rtconfig["pre-script"],
        "script": rtconfig["script"],
        "post-script": rtconfig["post-script"],
        "exit-script": rtconfig["exit-script"],
        "job_file_path": f"$HOME/cylc-run/{WORKFLOW}/log/job/{job_d}/job",
        "job_d": job_d,
        "namespace_hierarchy": task.namespace_hierarchy,
        "param_var": task.param_var,
        "submit_num": 1,
        "flow_nums": {1},
        "workflow_name": WORKFLOW,
        "task_id": f"{cycle_point}/{task.name}",
        "try_num": 1,
        "uuid_str": "00000000-0000-0000-0000-000000000000",
        "work_d": rtconfig["work sub-directory"],
    }


def annotate_for_shellcheck(job_file: Path) -> None:
    """Add to a job file what shellcheck would learn from Cylc's job.sh.

    Parameters
    ----------
    job_file : Path
        A job file written by Cylc's JobFileWriter.

    Raises
    ------
    ValueError
        If the job file is not laid out as expected, i.e. Cylc changed it.
    """
    text = job_file.read_text()
    for anchor, annotation in SHELLCHECK_ANNOTATIONS:
        if text.count(anchor) != 1:
            raise ValueError(f"{job_file}: expected one {anchor!r}")
        text = text.replace(anchor, annotation + anchor)
    job_file.write_text(text)


def main() -> None:
    """Render the job file of every task in the workflow."""
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument(
        "--set",
        "-s",
        dest="template_vars",
        action="append",
        default=[],
        metavar="NAME=VALUE",
        help="set a Jinja2 setting, as for `cylc validate --set`",
    )
    parser.add_argument(
        "--output",
        "-o",
        type=Path,
        required=True,
        help="directory to write <task>.sh into",
    )
    parser.add_argument(
        "flow",
        nargs="?",
        type=Path,
        default=Path(__file__).resolve().parent.parent / "flow.cylc",
        help="the workflow definition (default: this repository's flow.cylc)",
    )
    args = parser.parse_args()

    config = WorkflowConfig(
        WORKFLOW,
        args.flow,
        ValidateOptions(),
        load_template_vars(args.template_vars),
    )
    cycle_point = str(config.start_point)
    args.output.mkdir(parents=True, exist_ok=True)
    writer = JobFileWriter()
    for name, task in sorted(config.taskdefs.items()):
        job_d = f"{cycle_point}/{name}/01"
        # bash -n checks the syntax as the scheduler does; shellcheck the rest.
        job_file = args.output / f"{name}.sh"
        writer.write(str(job_file), job_conf(task, cycle_point, job_d))
        annotate_for_shellcheck(job_file)
        print(job_file)


if __name__ == "__main__":
    main()
