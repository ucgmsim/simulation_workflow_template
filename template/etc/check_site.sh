#!/usr/bin/env bash
# Check the Cylc host (the site's login node) can run a set, before `just
# install` spends anything.
#
#   just check-site SET              # or: NAME=.. SITE=.. UPLOAD_URL=.. etc/check_site.sh SET
#
# Every path comes from the flow itself (`cylc config`), so this checks what
# the workflow will use: the tools on the login node, the site's platform,
# the rclone remotes, the environment the tasks set up (spack or modules),
# the stores the flow fetches and builds into, the pins' data, the set's
# tables and the repository's state, and the Cylc monitor. Reports every
# problem, then fails if there were any.
set -uo pipefail
: "${SITE:?set SITE, e.g. SITE=nesi}" "${NAME:?set NAME}" "${UPLOAD_URL:?set UPLOAD_URL}"
set_name=${1:?usage: check_site.sh SET}

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root" || exit 1
problems=0
ok() { echo "ok      $*"; }
bad() {
    echo "MISSING $*" >&2
    problems=$((problems + 1))
}
note() { echo "note    $*"; }

for tool in cylc git rclone wget curl unzip python3 sha256sum tar; do
    if command -v "$tool" > /dev/null; then ok "$tool"; else bad "$tool on PATH"; fi
done
command -v cylc > /dev/null || {
    echo "cannot read the flow without cylc" >&2
    exit 1
}

# The set: its cycle order and this site's job shapes.
if [[ -s "$set_name/events.txt" ]]; then
    ok "$set_name/events.txt: $(wc -l < "$set_name/events.txt") events"
else
    bad "$set_name/events.txt: just realisations $set_name"
    echo "cannot read the flow without the set's events" >&2
    exit 1
fi
if cmp -s "$set_name/events.txt" <(cut -d' ' -f1 "$set_name/sw4_$SITE.txt" 2> /dev/null); then
    ok "$set_name/sw4_$SITE.txt gives each event a job shape"
else
    bad "$set_name/sw4_$SITE.txt with a job shape for each line of events.txt: cost the set"
fi

# The repository: `just install` refuses uncommitted changes.
if [[ -z "$(git status --porcelain 2> /dev/null || echo not-a-repository)" ]]; then
    ok "git tree committed ($(git rev-parse --short HEAD))"
else
    bad "a committed git tree: just install refuses uncommitted changes"
fi

sha=$(cut -d' ' -f1 container/runner.sif.sha256)
url=$(< container/runner.sif.url)
config() {
    cylc config . --set "NAME=\"$NAME\"" --set "SITE=\"$SITE\"" --set "SET=\"$set_name\"" \
        --set "UPLOAD_URL=\"$UPLOAD_URL\"" --set "CONTAINER_URL=\"$url\"" --set "CONTAINER_SHA256=\"$sha\"" \
        -i "$1" 2> /dev/null
}
setting() { sed -n "s/^{% set $1 = \"\(.*\)\" %}$/\1/p" flow.cylc; }

platform=$(config '[runtime][root]platform')
if [[ -z "$platform" ]]; then
    bad "a flow that cylc can read: just check"
    exit 1
fi
if cylc config -i "[platforms][$platform]" > /dev/null 2>&1; then
    ok "platform $platform in global.cylc"
else
    bad "platform $platform in ~/.cylc/flow/global.cylc: copy it from etc/global.cylc.example"
fi

# Dropbox: where the uploads go, and where the site table comes from.
if rclone lsd "${UPLOAD_URL%/*}" > /dev/null 2>&1; then
    ok "rclone can list ${UPLOAD_URL%/*}"
else
    bad "rclone access to ${UPLOAD_URL%/*} (rclone config; the uploads go to $UPLOAD_URL)"
fi
sites_url=$(setting SITES_URL)
if [[ -n "$(rclone lsf "$sites_url" 2> /dev/null)" ]]; then
    ok "rclone can read the site table $sites_url"
else
    bad "rclone access to the site table $sites_url"
fi

# The environment the tasks set up (spack or modules), and the tools from it.
setup_lines() {
    {
        config '[runtime][root]init-script'
        config "[runtime][$1]pre-script"
    } | grep -E '^\s*(\.|spack|module) ' || true
}
task_setup=$(setup_lines root)
if bash -ec "$task_setup"$'\n'"command -v apptainer" > /dev/null 2>&1; then
    ok "task environment with apptainer"
else
    bad "task environment with apptainer: $(tr '\n' ';' <<< "$task_setup")"
fi
sw4_setup=$(setup_lines sw4)
if bash -ec "$sw4_setup"$'\n'"command -v mpicxx || command -v mpirun" > /dev/null 2>&1; then
    ok "sw4 environment with MPI"
else
    bad "sw4 environment with MPI: $(tr '\n' ';' <<< "$sw4_setup")"
fi

# The stores the flow fetches and builds into, shared between workflows.
store() {
    local path
    path=$(config "[runtime][$2][environment]$1")
    if [[ -n "$path" ]] && mkdir -p "$path" 2> /dev/null && [[ -w "$path" ]]; then
        ok "$1 $path writable"
    else
        bad "writable $1 ${path:-(not set in site/$SITE.cylc)}"
    fi
}
store CONTAINER_DIR root
store NZCVM_STORE root
store SW4_ROOT build_sw4

# The pins' data: the container, and the NZCVM release's models and resources.
if curl -fsSLI -m 30 "$url" > /dev/null 2>&1; then
    ok "container link answers (container/runner.sif.url)"
else
    bad "the container at container/runner.sif.url: just build upload"
fi
release=$(setting NZCVM_RELEASE)
if files=$(curl -fsSL -m 30 "https://api.github.com/repos/ucgmsim/nzcvm/releases/tags/$release" |
    python3 -I bin/nzcvm_release.py /dev/stdin 2>&1); then
    ok "nzcvm $release release data: $(tail -n +2 <<< "$files" | cut -d' ' -f1 | xargs)"
else
    bad "nzcvm $release release data: $files"
fi

# The Cylc monitor (https://cylc.lispandfound.xyz): the cylc-monitor
# main-loop plugin uploads the workflow's log/db there. It must be installed
# beside the Cylc that runs the scheduler, turned on in global.cylc, and
# given a URL and a writer token the server accepts. A scheduler loads it
# only when it starts, so this is checked before `cylc play`, not after.
ask="ask Jake Faulkner for a writer token (README.md, Monitoring)"
cylc_version=$(cylc version 2> /dev/null)
if [[ "$(printf '%s\n' 8.7.0 "$cylc_version" | sort -V | head -1)" == 8.7.0 ]]; then
    ok "cylc $cylc_version (the monitor plugin needs 8.7 or later)"
else
    bad "cylc 8.7 or later for the monitor plugin, not $cylc_version"
fi
cylc_python="$(dirname "$(readlink -f "$(command -v cylc)")")/python"
if monitor_version=$("$cylc_python" -I -c "
from importlib.metadata import entry_points, version
entry_points(group='cylc.main_loop')['cylc_monitor']
print(version('cylc-monitor'))" 2> /dev/null); then
    ok "cylc-monitor $monitor_version installed beside cylc"
else
    bad "cylc-monitor in cylc's environment: uv tool install cylc-flow==8.7.0 --with cylc-monitor"
fi
if cylc config -i '[scheduler][main loop]plugins' 2> /dev/null | grep -q 'cylc monitor'; then
    ok "cylc monitor plugin on in global.cylc"
else
    bad "'plugins = cylc monitor' under [scheduler][[main loop]] in global.cylc"
fi
monitor_url=${CYLC_MONITOR_URL:-$(awk 'NR == 1 {print $1}' "$HOME/.config/cylc-monitor/url" 2> /dev/null)}
token_file=${CYLC_MONITOR_TOKEN_FILE:-$HOME/.config/cylc-monitor/token}
if [[ -z "$monitor_url" ]]; then
    bad "monitor URL in ~/.config/cylc-monitor/url (https://cylc.lispandfound.xyz)"
elif [[ ! -s "$token_file" ]]; then
    bad "monitor writer token in $token_file: $ask"
elif [[ "$(stat -c %a "$token_file")" != 600 ]]; then
    bad "monitor token $token_file readable only by you (chmod 600, not $(stat -c %a "$token_file"))"
else
    # A GET of the upload route: the server answers 405 (it wants a POST)
    # only to the writer token, 403 to any other, and stores nothing. The
    # token goes to curl through a file descriptor, not its command line,
    # which other users on the login node can see.
    status=$(curl -s -o /dev/null -w '%{http_code}' -m 15 \
        -H @<(printf 'Authorization: Bearer %s\n' "$(< "$token_file")") \
        "${monitor_url%/}/-/cylc/upload?workflow=check")
    case $status in
        405) ok "monitor $monitor_url accepts the writer token" ;;
        403) bad "a token the monitor $monitor_url accepts: $ask" ;;
        *) bad "monitor $monitor_url reachable from this host (HTTP ${status:-none})" ;;
    esac
fi
profiler=$(cylc config -i "[platforms][$platform][profiler]activate" 2> /dev/null)
if [[ "$profiler" == True ]]; then
    ok "cylc profiler on for $platform"
else
    note "cylc profiler off for $platform: the monitor shows what jobs asked for, not what they used"
fi

if ((problems)); then
    echo "$problems problem(s)" >&2
    exit 1
fi
echo "site ready"
