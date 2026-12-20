# The simulation campaign template (template/). `just test` is what CI runs.

root := justfile_directory()

[private]
default:
    @just --list

# Render the template for each purpose into OUT and run the result's `just check`.
test out=(root / "scratch/render"):
    #!/usr/bin/env bash
    set -euo pipefail
    rm -rf {{ out }}
    for purpose in validation forward; do
        uvx copier copy --vcs-ref HEAD --defaults \
            -d title="Test campaign" -d name=test_campaign -d cascade_user=someone -d purpose=$purpose \
            {{ root }} {{ out }}/$purpose
        just --justfile {{ out }}/$purpose/justfile check
        (cd {{ out }}/$purpose && uv run --no-sync ruff check . && uv run --no-sync ruff format --check .)
    done
