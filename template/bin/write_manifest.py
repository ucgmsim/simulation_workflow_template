"""Write an event's manifest.json: what ran, from which versions, and what came out.

    write_manifest.py EVENT_DIR --name NAME --set SET --event EVENT --site SITE ...

Run by the flow's `upload` task before it uploads. Standard library only: it
runs outside the container, with whatever python3 the site has (3.8 or later).

The manifest records

- the campaign, set, event and site, and when and where it was written;
- repository: the commit of the campaign the workflow was installed from, as
  `cylc install` recorded it (log/version/vcs.json), with any uncommitted
  changes, and the template it was generated from (.copier-answers.yml);
- pins: the container (URL and SHA-256), the NZCVM release and the files the
  site's store unpacked, SW4's commit and concrete spack spec, and the site
  table (URL and SHA-256);
- packages: `pip freeze` in the container;
- inputs: the realisation as it was installed, by SHA-256, before any task
  completed it;
- files: every result uploaded for the event that exists, with its size and
  SHA-256.

Written to EVENT_DIR/manifest.json.
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import os
import socket
from pathlib import Path

# The event's uploaded results, relative to its directory: keep in step with
# the `upload` task's list in flow.cylc.
RESULTS = [
    "realisation.json",
    "realisation.h5",
    "realisation.srf",
    "realisation.toml",
    "realisation.geojson",
    "realisation_subset.hf",
    "stoch.h5",
    "lf/realisation.json",
    "lf/realisation_subset.lf",
    "lf/realisation_subset.bb",
    "lf/intensity_measures.h5",
    "lf/shake_movie.mp4",
    "lf/shake_movie.json",
]


def sha256(path: Path) -> str:
    """The SHA-256 of a file.

    Parameters
    ----------
    path : Path
        The file.

    Returns
    -------
    str
        Its hex digest.
    """
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for block in iter(lambda: handle.read(1 << 24), b""):
            digest.update(block)
    return digest.hexdigest()


def lines(path: Path) -> list[str] | None:
    """A text file's lines, or None if it isn't there.

    Parameters
    ----------
    path : Path
        The file.

    Returns
    -------
    list[str] | None
        Its lines.
    """
    return path.read_text().splitlines() if path.is_file() else None


def repository(run_dir: Path) -> dict[str, object] | None:
    """The campaign's commit, from what `cylc install` recorded.

    Parameters
    ----------
    run_dir : Path
        The workflow run directory.

    Returns
    -------
    dict[str, object] | None
        The checkout's path, commit, description and uncommitted changes, and
        the template's answers; None if the source was not a repository.
    """
    vcs_file = run_dir / "log" / "version" / "vcs.json"
    if not vcs_file.is_file():
        return None
    vcs = json.loads(vcs_file.read_text())
    return {
        "path": vcs.get("working copy root path"),
        "commit": vcs.get("commit"),
        "describe": vcs.get("repository version"),
        # `git status --short` of the checkout it was installed from.
        "uncommitted_changes": vcs.get("status") or [],
        "template": lines(run_dir / ".copier-answers.yml"),
    }


def main() -> None:
    """Write the manifest of the event named on the command line."""
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("event_dir", type=Path, help="The event's directory in the share directory")
    parser.add_argument("--name", required=True, help="The campaign")
    parser.add_argument("--set", required=True, dest="set_name")
    parser.add_argument("--event", required=True)
    parser.add_argument("--site", required=True)
    parser.add_argument("--destination", required=True, help="Where the event is uploaded")
    parser.add_argument("--installed-realisation", type=Path, required=True)
    parser.add_argument("--container-url", required=True)
    parser.add_argument("--container-sha256", required=True)
    parser.add_argument("--nzcvm-release", required=True)
    parser.add_argument("--sw4-commit", required=True)
    parser.add_argument("--sites-url", required=True)
    parser.add_argument("--sites-sha256", required=True)
    args = parser.parse_args()

    run_dir = Path(os.environ["CYLC_WORKFLOW_RUN_DIR"])
    share_dir = Path(os.environ["CYLC_WORKFLOW_SHARE_DIR"])
    event_dir: Path = args.event_dir
    manifest = {
        "campaign": args.name,
        "set": args.set_name,
        "event": args.event,
        "site": args.site,
        "workflow": os.environ.get("CYLC_WORKFLOW_ID"),
        "cycle": os.environ.get("CYLC_TASK_CYCLE_POINT"),
        # Not dt.UTC: the site's python3 may be older than 3.11.
        "written": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),  # noqa: UP017
        "host": socket.getfqdn(),
        "destination": args.destination,
        "repository": repository(run_dir),
        "pins": {
            "container": {"url": args.container_url, "sha256": args.container_sha256},
            "nzcvm": {"release": args.nzcvm_release, "files": lines(share_dir / "nzcvm_data" / "RELEASE")},
            "sw4": {"commit": args.sw4_commit, "spack_spec": lines(share_dir / "sw4-build" / "sw4_spec.txt")},
            "sites": {"url": args.sites_url, "sha256": args.sites_sha256},
        },
        "packages": lines(share_dir / "pip-freeze.txt"),
        "inputs": {
            "realisation": {
                "path": str(args.installed_realisation.relative_to(run_dir)),
                "sha256": sha256(args.installed_realisation),
            }
        },
        "files": [
            {"path": name, "bytes": (event_dir / name).stat().st_size, "sha256": sha256(event_dir / name)}
            for name in RESULTS
            if (event_dir / name).is_file()
        ],
    }
    (event_dir / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print(f"{event_dir / 'manifest.json'}: {len(manifest['files'])} files")


if __name__ == "__main__":
    main()
