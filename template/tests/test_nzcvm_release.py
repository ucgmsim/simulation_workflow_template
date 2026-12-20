"""bin/nzcvm_release.py: each data file from the release's assets, or else its description."""

import pytest
from nzcvm_release import data_file

SHA_A = "a" * 64
SHA_B = "b" * 64
DROPBOX = "https://www.dropbox.com/scl/fi/x/{name}?rlkey=k&dl=0"


def asset(name: str, sha: str | None) -> dict:
    """A GitHub release asset, with its digest if it has one."""
    return {
        "name": name,
        "browser_download_url": f"https://github.com/ucgmsim/nzcvm/releases/download/TAG/{name}",
        "digest": f"sha256:{sha}" if sha else None,
    }


def row(name: str, sha: str) -> str:
    """A row of the release description's data table."""
    return f"| [{name}]({DROPBOX.format(name=name)}) | 1 GB | `{sha}` |\n"


def test_assets() -> None:
    # v2026.12 releases: both files are assets.
    release = {"assets": [asset("models-v1.zip", SHA_A), asset("resources-v1.zip", SHA_B)], "body": ""}
    assert data_file(release, "v1", "models")[0::2] == ("models-v1.zip", SHA_A)
    assert data_file(release, "v1", "resources")[0::2] == ("resources-v1.zip", SHA_B)


def test_description_links_download_directly() -> None:
    release = {"assets": [], "body": row("models-v1.zip", SHA_A) + row("resources.zip", SHA_B)}
    name, url, sha = data_file(release, "v1", "resources")
    assert (name, sha) == ("resources.zip", SHA_B)
    assert url.endswith("dl=1")


def test_models_asset_with_resources_in_description() -> None:
    # v2026.11.5: the models are an asset, the resources still on Dropbox.
    release = {"assets": [asset("models-v1.zip", SHA_A)], "body": row("resources.zip", SHA_B)}
    assert data_file(release, "v1", "models")[0] == "models-v1.zip"
    assert data_file(release, "v1", "resources")[0] == "resources.zip"


@pytest.mark.parametrize(
    "release",
    [
        {"assets": [], "body": row("models-v1.zip", SHA_A)},
        {"assets": [asset("resources-v1.zip", None)], "body": row("resources.zip", SHA_B)},
    ],
)
def test_missing_or_unchecked_resources_fail(release: dict) -> None:
    with pytest.raises(SystemExit):
        data_file(release, "v1", "resources")
