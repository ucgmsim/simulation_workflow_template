#!/usr/bin/env bash
# Set up your account on Cascade or Mahuika (HPC3) to run this campaign: uv,
# just, Cylc with the monitor plugin, and what they need to be found and
# configured. On the login node, from your clone of the repository:
#
#   etc/setup_site.sh
#
# then log in again, and `just check-site SET` and `just install SET`.
#
# Everything goes under your home directory, except Cylc's run directories,
# which hold the simulations' output and go to scratch (RUN_FOLDER). It is safe
# to run again: it keeps what is already there, and does only the rest. What
# only you can do (the monitor token, the Dropbox login) it asks for or lists
# at the end.
set -euo pipefail

# What differs between the clusters, told apart by their filesystems. The
# projects here are whose scratch holds the run directories; the one the jobs
# are charged to is in site/<site>.cylc, and may be another.
#   run_folder     where ~/cylc-run and ~/cylc-src point
#   job_runner     of the platform the site file names, etc/global.cylc.example
if [[ -d /nesi/nobackup ]]; then
    site=nesi
    project=nesi00213
    run_folder=/nesi/nobackup/$project/RunFolder/$USER
    platform=mahuika
    job_runner=slurm
elif [[ -d /uoc/project/uoc40001 ]]; then
    site=cascade
    project=uoc40001
    run_folder=/uoc/project/$project/scratch/$USER
    platform=cascade
    job_runner=pbs
else
    echo "neither /nesi/nobackup nor /uoc/project/uoc40001 is here: run this on Mahuika's or Cascade's login node" >&2
    exit 1
fi
RUN_FOLDER=${RUN_FOLDER:-$run_folder}
UV_VERSION=0.14.0
UV_SHA256=faea6f7a44be208b108a0356a889cad02491e558920276c8622cf8c9d2caca08
RCLONE_VERSION=v1.76.1
RCLONE_SHA256=76e009a1d5d9325eeec3f9e0f6140c48f7b06a8cc66cec4d8ce8f1024ffa6c31
JUST_VERSION=1.60.0
CYLC_VERSION_PIN=8.7.0
CYLC_MONITOR_VERSION=2026.11.4
PYTHON_VERSION=3.13
MONITOR_URL=https://cylc.lispandfound.xyz

root=$(cd "$(dirname "$0")/.." && pwd)
bin=$HOME/.local/bin
todo=()
ok() { echo "ok      $*"; }
did() { echo "done    $*"; }
later() {
    echo "TO DO   $*"
    todo+=("$*")
}
# Download a release archive into $tmp and check it: fetch URL SHA256.
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fetch() {
    curl -fsSL -o "$tmp/$(basename "$1")" "$1"
    echo "$2  $tmp/$(basename "$1")" | sha256sum --check --quiet
}
# What a new login shell, and so a Cylc job, finds on PATH.
in_login_shell() {
    env -i HOME="$HOME" USER="$USER" LOGNAME="$USER" TERM=dumb bash -lc "$1" 2> /dev/null
}

echo "Setting up $USER for site $site ($platform)"
mkdir -p "$bin"
export PATH="$bin:$PATH"

# ---------------------------------------------------------- directories --

mkdir -p "$RUN_FOLDER" || {
    echo "cannot create $RUN_FOLDER: are you in project $project? Or name another with RUN_FOLDER=..." >&2
    exit 1
}
for name in cylc-src cylc-run; do
    link=$HOME/$name
    target=$RUN_FOLDER/$name
    mkdir -p "$target"
    # An empty directory is safe to replace; rmdir refuses any other.
    if [[ -d "$link" && ! -L "$link" ]]; then rmdir "$link" 2> /dev/null || true; fi
    if [[ "$(readlink -f "$link")" == "$(readlink -f "$target")" ]]; then
        ok "$link -> $target"
    elif [[ -L "$link" ]]; then
        later "$link points to $(readlink "$link"), not $target: check that is on scratch"
    elif [[ -e "$link" ]]; then
        later "$link is a directory with files in it: with no workflow running, move them to $target, then: rmdir ~/$name && ln -s $target ~/$name"
    else
        ln -s "$target" "$link"
        did "$link -> $target"
    fi
done

# ---------------------------------------------------------------- tools --

if command -v uv > /dev/null; then
    ok "$(uv --version)"
else
    fetch "https://github.com/astral-sh/uv/releases/download/$UV_VERSION/uv-x86_64-unknown-linux-musl.tar.gz" "$UV_SHA256"
    tar -xzf "$tmp/uv-x86_64-unknown-linux-musl.tar.gz" -C "$tmp" --strip-components=1
    install -m 755 "$tmp/uv" "$tmp/uvx" "$bin/"
    did "$(uv --version) in $bin"
fi

if command -v just > /dev/null; then
    ok "$(just --version)"
else
    uv tool install --managed-python --python "$PYTHON_VERSION" "rust-just==$JUST_VERSION"
    did "$(just --version)"
fi

# Keep a Cylc that already has the plugin: a scheduler may be running from it.
has_monitor() {
    local cylc version
    cylc=$(command -v cylc) || return 1
    version=$(cylc version) || return 1
    [[ "$(printf '%s\n' 8.7.0 "$version" | sort -V | head -1)" == 8.7.0 ]] || return 1
    "$(dirname "$(readlink -f "$cylc")")/python" -I -c "
from importlib.metadata import entry_points
entry_points(group='cylc.main_loop')['cylc_monitor']" 2> /dev/null
}
if has_monitor; then
    ok "cylc $(cylc version) with cylc-monitor"
else
    uv tool install --managed-python --python "$PYTHON_VERSION" \
        "cylc-flow==$CYLC_VERSION_PIN" --with "cylc-monitor==$CYLC_MONITOR_VERSION"
    hash -r
    has_monitor || {
        echo "$(command -v cylc) still has no cylc-monitor: another Cylc is ahead of $bin on PATH" >&2
        exit 1
    }
    did "cylc $(cylc version) with cylc-monitor"
fi

# The remote the justfile uploads to, e.g. `dropbox`, and whether your rclone
# config has it. Only the section's name is looked for: the file holds tokens.
remote=$(sed -n 's/^upload_url := "\([^:]*\):.*/\1/p' "$root/justfile")
has_remote() {
    grep -qsxF "[$remote]" "${RCLONE_CONFIG:-$HOME/.config/rclone/rclone.conf}" "$HOME/.rclone.conf"
}

# If you already use rclone, yours is left as it is. If not: Mahuika has it as
# a module, which the flow's jobs don't load, so the module's (one
# self-contained binary) is linked where they will find it; on Cascade a
# release is installed.
if in_login_shell 'command -v rclone' > /dev/null || [[ -x "$bin/rclone" ]]; then
    ok "rclone"
elif has_remote; then
    later "rclone is set up, but a login shell, and so a job, does not find it: put it on PATH in your ~/.bash_profile"
elif [[ "$site" == nesi ]]; then
    if rclone=$(in_login_shell 'module load rclone && command -v rclone' | tail -1) && [[ -x "$rclone" ]]; then
        ln -sfn "$rclone" "$bin/rclone"
        did "rclone, linked from the module: $rclone"
    else
        later "put rclone on PATH ('module load rclone' did not provide it)"
    fi
else
    archive=rclone-$RCLONE_VERSION-linux-amd64
    fetch "https://github.com/rclone/rclone/releases/download/$RCLONE_VERSION/$archive.zip" "$RCLONE_SHA256"
    unzip -q "$tmp/$archive.zip" -d "$tmp"
    install -m 755 "$tmp/$archive/rclone" "$bin/"
    did "$(rclone version | head -1) in $bin"
fi

# Cylc's jobs start with `bash -l`, so ~/.local/bin must be on a login
# shell's PATH, not only this one's.
# shellcheck disable=SC2016 # for the login shell to expand, not this script
if [[ ":$(in_login_shell 'echo "$PATH"' | tail -1):" == *":$bin:"* ]]; then
    ok "$bin on a login shell's PATH"
else
    # bash reads only the first of these that exists.
    profile=$HOME/.bash_profile
    for file in .bash_profile .bash_login .profile; do
        if [[ -f "$HOME/$file" ]]; then
            profile=$HOME/$file
            break
        fi
    done
    # shellcheck disable=SC2016 # for the profile to expand, not this script
    [[ -f "$profile" ]] || echo 'test -r ~/.bashrc && . ~/.bashrc' > "$profile"
    # shellcheck disable=SC2016
    printf '\n# uv, just, cylc (etc/setup_site.sh)\nexport PATH="$HOME/.local/bin:$PATH"\n' >> "$profile"
    did "$bin put on PATH in $profile"
fi
if [[ "$(in_login_shell 'command -v cylc' | tail -1)" != "$(command -v cylc)" ]]; then
    later "a login shell must find $(command -v cylc) first, as Cylc's jobs do: check your ~/.bash_profile and ~/.bashrc"
fi

# ------------------------------------------------------- Cylc's settings --

# Cylc merges a section that appears twice, so what is missing can be
# appended to a global.cylc that already has other settings.
global=$HOME/.cylc/flow/global.cylc
mkdir -p "$(dirname "$global")"
if [[ -f "$global" ]]; then
    cylc config > /dev/null || {
        echo "cylc cannot read $global: fix it first" >&2
        exit 1
    }
    cp -n "$global" "$global.before-setup"
fi
if cylc config -i "[platforms][$platform]" > /dev/null 2>&1; then
    ok "platform $platform in $global"
else
    # As in etc/global.cylc.example, with the profiler on, so that the
    # monitor shows what jobs used and not only what they asked for.
    cat >> "$global" << END

[platforms]
    [[$platform]]
        hosts = localhost
        job runner = $job_runner
        install target = localhost
        [[[profiler]]]
            activate = True
END
    did "platform $platform added to $global"
fi
# --defaults: without it Cylc fails on a setting the file doesn't give.
plugins=$(cylc config --defaults -i '[scheduler][main loop]plugins')
if [[ "$plugins" == *"cylc monitor"* ]]; then
    ok "cylc monitor plugin on in $global"
else
    # The setting replaces the list, so keep the plugins already on.
    cat >> "$global" << END

[scheduler]
    [[main loop]]
        plugins = ${plugins:+$plugins, }cylc monitor
END
    did "cylc monitor plugin turned on in $global"
fi
cylc config > /dev/null

# -------------------------------------------------------------- monitor --

monitor=$HOME/.config/cylc-monitor
mkdir -p "$monitor"
chmod 700 "$monitor"
if [[ -s "$monitor/url" ]]; then
    ok "monitor URL $(head -1 "$monitor/url")"
else
    echo "$MONITOR_URL" > "$monitor/url"
    did "monitor URL $MONITOR_URL"
fi
if [[ ! -s "$monitor/token" && -t 0 ]]; then
    read -rsp "Cylc monitor writer token, from Jake Faulkner (hidden; Enter to skip): " token
    echo
    if [[ -n "$token" ]]; then
        install -m 600 /dev/stdin "$monitor/token" <<< "$token"
    fi
    unset token
fi
if [[ -s "$monitor/token" ]]; then
    chmod 600 "$monitor/token"
    ok "monitor token in $monitor/token"
else
    later "ask Jake Faulkner for a Cylc monitor writer token, then run this again and paste it"
fi

# -------------------------------------------------------------- Dropbox --

if has_remote; then
    ok "rclone remote $remote"
else
    later "log rclone in to Dropbox: 'rclone config', a new remote named '$remote' of type dropbox. It needs a browser: answer No to auto config and run the 'rclone authorize' line it prints on your own computer"
fi

echo
if ((${#todo[@]})); then
    echo "Still to do:"
    printf '  - %s\n' "${todo[@]}"
    echo
fi
echo "Log in again (or: exec bash -l), then in $root:"
# The justfile's site, unless told otherwise.
just=just
grep -qx "site := \"$site\"" "$root/justfile" || just="just site=$site"
echo "  $just check-site example"
echo "  $just install example"
