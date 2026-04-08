# hyprwhspr-nix

A thin, Nix-focused overlay on top of [`goodroot/hyprwhspr`](https://github.com/goodroot/hyprwhspr).

This repository does **not** fork the upstream source tree. It carries only the
files needed to manage hyprwhspr's Python dependencies with [`uv`](https://github.com/astral-sh/uv)
and to build/run it on Nix via [`uv2nix`](https://github.com/pyproject-nix/uv2nix):

- `pyproject.toml` — declares hyprwhspr's runtime dependencies and optional extras
- `.python-version` — pins the Python interpreter (managed by `uv`, **never** the system one)
- `uv.lock` — fully resolved, reproducible dependency lock
- `flake.nix` — Nix flake (added in a follow-up commit) wiring uv2nix to the lock

## Goals

- **Zero reliance on system Python.** The interpreter is downloaded and managed
  by `uv` (or by Nix via the flake). Distro packages like `python3-gi`,
  `python3-dbus`, etc. are not required.
- **Reproducible.** `uv.lock` pins every transitive dependency. The flake adds
  hash-locked Nix builds on top.
- **Mergeable.** Upstream's source tree under `goodroot/hyprwhspr` is consumed
  as-is; this repo only adds files that do not exist upstream, so syncing new
  upstream releases is conflict-free.

## Status

Bootstrap commit. Source-tree integration with upstream and the `flake.nix`
land in subsequent commits.
