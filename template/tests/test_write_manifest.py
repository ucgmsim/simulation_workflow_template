"""The event manifest."""

import json
import subprocess
import sys
from pathlib import Path

import write_manifest

ROOT = Path(__file__).resolve().parent.parent


def test_manifest_records_commit_pins_and_files(tmp_path: Path) -> None:
    run_dir = tmp_path / "run"
    event_dir = run_dir / "share" / "ev1"
    (event_dir / "lf").mkdir(parents=True)
    (run_dir / "log" / "version").mkdir(parents=True)
    (run_dir / "log" / "version" / "vcs.json").write_text(
        json.dumps({"commit": "abc123", "repository version": "abc123-dirty", "status": [" M flow.cylc"]})
    )
    (run_dir / "set" / "ev1").mkdir(parents=True)
    (run_dir / "set" / "ev1" / "realisation.json").write_text("{}")
    (run_dir / "share" / "pip-freeze.txt").write_text("ucgmsim-workflow==1\n")
    (event_dir / "realisation.json").write_text('{"a": 1}')
    (event_dir / "lf" / "intensity_measures.h5").write_bytes(b"ims")
    subprocess.run(
        [
            sys.executable,
            "-I",
            str(ROOT / "bin" / "write_manifest.py"),
            str(event_dir),
            *("--name", "campaign", "--set", "set", "--event", "ev1", "--site", "nesi"),
            *("--destination", "remote:campaign/set/ev1"),
            *("--installed-realisation", str(run_dir / "set" / "ev1" / "realisation.json")),
            *("--container-url", "https://example.org/runner.sif", "--container-sha256", "0"),
            *("--nzcvm-release", "v1", "--sw4-commit", "deadbeef"),
            *("--sites-url", "remote:sites.parquet", "--sites-sha256", "1"),
        ],
        check=True,
        env={"CYLC_WORKFLOW_RUN_DIR": str(run_dir), "CYLC_WORKFLOW_SHARE_DIR": str(run_dir / "share")},
    )
    manifest = json.loads((event_dir / "manifest.json").read_text())
    assert manifest["repository"]["commit"] == "abc123"
    assert manifest["repository"]["uncommitted_changes"] == [" M flow.cylc"]
    assert manifest["pins"]["sw4"] == {"commit": "deadbeef", "spack_spec": None}
    assert manifest["packages"] == ["ucgmsim-workflow==1"]
    assert manifest["inputs"]["realisation"]["path"] == "set/ev1/realisation.json"
    assert [f["path"] for f in manifest["files"]] == ["realisation.json", "lf/intensity_measures.h5"]
    assert manifest["files"][1]["sha256"] == write_manifest.sha256(event_dir / "lf" / "intensity_measures.h5")


def test_results_are_the_upload_tasks_files() -> None:
    """RESULTS names the files `upload` includes, so the manifest covers what is uploaded."""
    flow = (ROOT / "flow.cylc").read_text()
    upload = flow[flow.index("[[upload]]") : flow.index("[[cleanup]]")]
    for name in write_manifest.RESULTS:
        stem = name.rsplit(".", 1)[0]
        assert f'"/{stem}.' in upload, f"{name} is not in upload's --include list"
