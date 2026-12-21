# Simulation workflow template

A [copier](https://copier.readthedocs.io) template for a ground-motion
simulation campaign: sets of realisations, and one Cylc workflow that runs a
set with one cycle per event (rupture generator, SW4 with topography,
hf-simulation, broadband, intensity measures, IMDB, shake movie, upload).
Taken from ucgmsim/unified_validation_workflow.

    uvx copier copy gh:ucgmsim/simulation_workflow_template ~/src/<name>
    cd ~/src/<name> && git init -b main && just check

and later, to pull template changes into a campaign:

    uvx copier update

It asks for a title, a short name, the purpose (validation of recorded
events, or forward simulation of NSHM ruptures), the default site, each
site's project and user, and where results are uploaded. The purpose decides how `just realisation` builds a
realisation and whether the flow writes residual slices.

## What a campaign gets

- `justfile`: `realisation`, `realisations`, `events`, `check`,
  `check-site`, `install`, `results`, `build`, `upload`.
- `etc/setup_site.sh`: sets up a new user's account on Cascade or Mahuika (uv,
  just, Cylc, the monitor, run directories on scratch).
- `just check-site`: a preflight for a login node (tools, platform, Dropbox,
  task environment, stores, the Cylc monitor).
- A `manifest.json` uploaded with each event: the commit, pins, packages and
  checksums that made it. `just install` refuses an uncommitted tree.
- `flow.cylc` with substitution-only Jinja2, `site/cascade.cylc` and
  `site/nesi.cylc`, the `event_slot` xtrigger, and the checks CI runs
  (`etc/`, `tests/`).
- `example/`: a set of one small event, so `just check` passes on a fresh
  copy and `just install example` tries a site.
- A `uv` project (`package = false`), lefthook hooks and ucgmsim's shared CI.

Costing is not here. A set's SW4 job shapes (`<set>/sw4_<site>.txt`) come from
the cost-realisations skill.

## The Claude skill

`template/.claude/skills/simulation-workflow/` is a Claude Code skill for
starting, running, repairing and reproducing campaigns: what to settle
before starting, getting a login node ready (the Cylc monitor included), a
runbook for failures, a cookbook of variations, and how to trace a result
through its `manifest.json`. Every campaign carries it. To have it before
there is a campaign:

    git clone https://github.com/ucgmsim/simulation_workflow_template
    cp -r simulation_workflow_template/template/.claude/skills/simulation-workflow ~/.claude/skills/

## Working on the template

`template/` is what gets copied. Cylc and just both write `{{ }}` and
`{% %}`, so the template's own Jinja2 uses `[= value =]` and
`[% statement %]`, and only files ending `.jinja` are rendered.

    just test        # render both purposes and run each one's `just check`
