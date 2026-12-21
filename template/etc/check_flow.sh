#!/usr/bin/env bash
# Check flow.cylc as CI does: its Jinja2 is substitutions only
# (etc/check_jinja.py); then for every site and every set with events, each
# set's tables agree, `cylc validate` passes and every task's job script,
# rendered as the scheduler would write it, passes shellcheck. Then the
# repository's own shell scripts.
#
#   uv sync && uvx --from shellcheck-py==0.11.0.1 etc/check_flow.sh
set -euo pipefail

cd "$(dirname "$0")/.."

SITES=(cascade nesi)
mapfile -t SETS < <(find . -mindepth 2 -maxdepth 2 -name events.txt -printf '%h\n' | sed 's|^\./||' | sort)

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Validate against the clusters' platforms rather than whatever ~/.cylc holds.
mkdir -p "$work/conf"
cp etc/global.cylc.example "$work/conf/global.cylc"
export CYLC_CONF_PATH="$work/conf"

status=0

# A set with a list but no cycle order isn't checked below: say so.
for list in */list.txt; do
    if [[ -f "$list" && ! -s "${list%/*}/events.txt" ]]; then
        echo "${list%/*}/ has no events.txt, so it is not checked: just realisations ${list%/*}" >&2
    fi
done

# cylc install refuses a source directory holding one of its run directory's
# names, ignored or not.
for reserved in log share work _cylc-install .service runN; do
    if [[ -e "$reserved" ]]; then
        echo "$reserved/ is in the source directory: cylc install would refuse it" >&2
        status=1
    fi
done

echo "::group::Jinja2"
uv run --no-sync python etc/check_jinja.py flow.cylc site/*.cylc || status=1
echo "::endgroup::"

sha=$(cut -d' ' -f1 container/runner.sif.sha256)
url=$(<container/runner.sif.url)
for set in "${SETS[@]}"; do
    # Each set's events.txt, sw4_<site>.txt and realisations must agree.
    listed=$(sort "$set/events.txt")
    present=$(find "$set" -mindepth 2 -maxdepth 2 -name realisation.json | cut -d/ -f2 | sort)
    if [[ "$listed" != "$present" ]]; then
        echo "$set/events.txt and $set/*/realisation.json differ" >&2
        status=1
    fi
    for site in "${SITES[@]}"; do
        if ! cmp -s "$set/events.txt" <(cut -d' ' -f1 "$set/sw4_$site.txt"); then
            echo "$set/sw4_$site.txt is not in events.txt's order" >&2
            status=1
        fi
        args=(--set 'NAME="check"' --set 'UPLOAD_URL="check:"' --set "SITE=\"$site\"" --set "SET=\"$set\"" --set "CONTAINER_URL=\"$url\"" --set "CONTAINER_SHA256=\"$sha\"")
        echo "::group::$set on $site"
        uv run --no-sync cylc validate . "${args[@]}" || status=1
        uv run --no-sync python etc/render_job_scripts.py "${args[@]}" \
            --output "$work/jobs/$set-$site" >/dev/null || status=1
        shellcheck "$work/jobs/$set-$site"/*.sh || status=1
        echo "::endgroup::"
    done
done

echo "::group::bin/ and etc/ shell scripts"
shellcheck bin/*.sh etc/*.sh || status=1
echo "::endgroup::"

exit "$status"
