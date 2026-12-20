#!/usr/bin/env python3
"""The NZCVM data files of an nzcvm release, with their download links and checksums.

    nzcvm_release.py RELEASE_JSON

RELEASE_JSON is GitHub's API record of an ucgmsim/nzcvm release
(https://api.github.com/repos/ucgmsim/nzcvm/releases/latest, or
releases/tags/<tag>). This prints the release's tag, then one line for each
file the velocity model reads, the release's models and the resources (DEM,
Vs30 and coastline):

    TAG
    NAME URL SHA256

Each file is taken from the release's own assets if it is one
(`models-<tag>.zip`, `resources-<tag>.zip`: v2026.11.5 has the models there,
v2026.12 releases both), with the SHA-256 GitHub records for it (its
`digest`, the same as the `.sha256` asset beside it). Otherwise it is taken
from the release description, where earlier releases list their data as a
table of `[file](link)` and its SHA-256 on Dropbox (`models-<tag>.zip`,
`resources.zip`), the links made direct downloads (`dl=1`). It fails if either file, or its checksum,
is missing: the velocity model must never fall back on data from somewhere
else.

Standard library only: it runs on the scheduler host.
"""

import json
import re
import sys
from pathlib import Path

ROW = re.compile(r"\|\s*\[(?P<name>[^\]]+)\]\((?P<url>[^)]+)\)\s*\|[^|]*\|\s*`(?P<sha>[0-9a-f]{64})`\s*\|")


def data_file(release: dict, tag: str, kind: str) -> tuple[str, str, str]:
    """One of the release's data files: its own asset, or else the description's row.

    Parameters
    ----------
    release : dict
        GitHub's record of the release.
    tag : str
        The release's tag.
    kind : str
        `models` or `resources`.

    Returns
    -------
    tuple[str, str, str]
        The file's name, download link and SHA-256.
    """
    assets = {a["name"]: a for a in release.get("assets") or []}
    name = f"{kind}-{tag}.zip"
    if name in assets:
        digest = assets[name].get("digest") or ""
        if not digest.startswith("sha256:"):
            sys.exit(f"nzcvm {tag}'s {name} asset has no SHA-256")
        return name, assets[name]["browser_download_url"], digest.removeprefix("sha256:")
    rows = {m["name"]: m for m in ROW.finditer(release.get("body") or "")}
    # Before the assets, the resources were one file for every release.
    for listed in (name, f"{kind}.zip"):
        if listed in rows:
            url = rows[listed]["url"].replace("dl=0", "dl=1")
            if "dl=1" not in url:
                url += ("&" if "?" in url else "?") + "dl=1"
            return listed, url, rows[listed]["sha"]
    sys.exit(f"nzcvm {tag}'s release has no {kind} file with a SHA-256")


def main() -> None:
    """Print the tag of the release in sys.argv[1], then its data files."""
    release = json.loads(Path(sys.argv[1]).read_text())
    tag = release["tag_name"]
    files = [data_file(release, tag, kind) for kind in ("models", "resources")]
    print(tag)
    for name, url, sha in files:
        print(name, url, sha)


if __name__ == "__main__":
    main()
