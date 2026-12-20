#!/usr/bin/env bash
# Build SW4 at a commit with the spack setup in the sw4 fork (its install.sh).
#
#   build_sw4.sh COMMIT OUTPUT_DIR
#
# Environment:
#   SW4_URL        the sw4 git remote
#   SW4_ROOT       persistent build root: the sw4 checkout and the private spack
#                  live here, so later builds only recompile what changed
#   SW4_VARIANTS   extra variants for the sw4 spec (install.sh --variants)
#   SW4_COMPILER   compiler to build everything with (install.sh --compiler;
#                  default: the newest GCC it finds)
#   SPACK_MODULES  environment modules for install.sh to load (--modules)
#   SW4_BUILD_JOBS parallel build jobs (default: the Slurm task's CPUs, else all)
#   SW4_MPI_PREFIX the host MPI's install root (install.sh --mpi-prefix;
#                  default: install.sh derives it from mpicc, which for
#                  oneAPI MPI is one component too deep)
#   LOG_DIR        where to copy the build's logs (default: the Cylc task's
#                  log directory, else OUTPUT_DIR/spack-logs)
#
# Writes to OUTPUT_DIR:
#   sw4                 symlink to the installed binary
#   sw4_spec.txt        the concrete spec of the build
#   sw4_prefix          the install prefix
#   spack.lock          the concretized environment
set -euo pipefail

commit=$1
out=$2
src=$SW4_ROOT/src
spack_prefix=$SW4_ROOT/spack-prefix
stage=$SW4_ROOT/stage
log_dir=${LOG_DIR:-${CYLC_TASK_LOG_DIR:+$CYLC_TASK_LOG_DIR/spack}}
log_dir=${log_dir:-$out/spack-logs}

# Copy every staged package's logs, and install.sh's host config and
# concretization log, where they outlive the stage: the job's log directory.
# Spack's own logs for installed packages are in each prefix's .spack/.
save_logs() {
    mkdir -p "$log_dir"
    cp -f "$src/spack-env/host/"{host.yaml,concretize.log} "$log_dir/" 2>/dev/null || true
    [[ -d "$stage" ]] || return 0
    # Spack nests the stage in a per-user directory: STAGE/<user>/spack-stage-*.
    find "$stage" -maxdepth 2 -name '*.log' -exec cp -fL {} "$log_dir/" \;
    local dir name
    for dir in "$stage"/*/spack-stage-*/; do
        [[ -d "$dir" ]] || continue
        name=$(basename "$dir")
        mkdir -p "$log_dir/$name"
        (cd "$dir" && find . -maxdepth 5 \( -name 'spack-build-*.txt' -o -name 'spack-configure-args.txt' \
            -o -name config.log -o -name CMakeError.log -o -name CMakeOutput.log \
            -o -name CMakeConfigureLog.yaml \) -exec cp -fL --parents {} "$log_dir/$name/" \;) 2>/dev/null || true
    done
    echo "Build logs copied to $log_dir"
}

if [[ ! -d "$src/.git" ]]; then
    git clone --quiet "$SW4_URL" "$src"
fi
# install.sh refuses a commit no remote branch contains, so fetch them all.
git -C "$src" fetch --quiet --prune origin
# install.sh rewrites the tracked spack.lock, so a plain checkout would refuse.
git -C "$src" checkout --quiet --force --detach "$commit"

# Stage builds under SW4_ROOT, not Spack's default of the job's TMPDIR, which
# Slurm deletes when the job ends. Start each build with an empty stage, so
# the logs copied afterwards are this build's.
rm -rf "$stage"
args=(--prefix "$spack_prefix" --build-stage "$stage" --jobs "${SW4_BUILD_JOBS:-${SLURM_CPUS_PER_TASK:-$(nproc)}}")
[[ -n "${SW4_VARIANTS:-}" ]] && args+=(--variants "$SW4_VARIANTS")
[[ -n "${SW4_COMPILER:-}" ]] && args+=(--compiler "$SW4_COMPILER")
[[ -n "${SPACK_MODULES:-}" ]] && args+=(--modules "$SPACK_MODULES")
[[ -n "${SW4_MPI_PREFIX:-}" ]] && args+=(--mpi-prefix "$SW4_MPI_PREFIX")
status=0
"$src/install.sh" "${args[@]}" || status=$?
save_logs
(( status == 0 )) || exit "$status"

# The same isolation install.sh uses, so this spack sees the same config.
export SPACK_DISABLE_LOCAL_CONFIG=1
export SPACK_USER_CACHE_PATH="$spack_prefix/user-cache"
set +u
# shellcheck source=/dev/null  # The private spack, cloned above.
source "$spack_prefix/spack/share/spack/setup-env.sh"
set -u

env_dir=$src/spack-env
prefix=$(spack -e "$env_dir" location -i sw4)
mkdir -p "$out"
ln -sfn "$prefix/bin/sw4" "$out/sw4"
echo "$prefix" > "$out/sw4_prefix"
spack -e "$env_dir" spec -l --install-status sw4 > "$out/sw4_spec.txt"

cp "$env_dir/spack.lock" "$out/spack.lock"
