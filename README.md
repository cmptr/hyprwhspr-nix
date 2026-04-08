# hyprwhspr-nix

A thin, Nix-focused overlay on top of [`goodroot/hyprwhspr`](https://github.com/goodroot/hyprwhspr).

This repository does **not** fork the upstream source tree. It carries only the
files needed to manage hyprwhspr's Python dependencies with [`uv`](https://github.com/astral-sh/uv)
and to build/run it on Nix via [`uv2nix`](https://github.com/pyproject-nix/uv2nix):

- `pyproject.toml` — declares hyprwhspr's runtime dependencies and optional extras
- `.python-version` — pins the Python interpreter (managed by `uv`, **never** the system one)
- `uv.lock` — fully resolved, reproducible dependency lock
- `flake.nix` — Nix flake wiring uv2nix to the lock and producing a runnable
  package output combined with a pinned upstream source

## Goals

- **Zero reliance on system Python.** The interpreter is downloaded and managed
  by `uv` (or by Nix via the flake). Distro packages like `python3-gi`,
  `python3-dbus`, etc. are not required.
- **Reproducible.** `uv.lock` pins every transitive dependency. The flake adds
  hash-locked Nix builds on top.
- **Mergeable.** Upstream's source tree under `goodroot/hyprwhspr` is consumed
  as-is via a pinned flake input, so syncing new upstream releases is just
  `nix flake update hyprwhspr-upstream`.

## Usage

Build and run on NixOS / any Nix-enabled system:

```sh
nix build .#default
./result/bin/hyprwhspr status
./result/bin/hyprwhspr model download base
./result/bin/hyprwhspr            # start the daemon
```

The default package includes the `mic-osd` extra (GTK4 microphone overlay).
The `elevenlabs` and `parakeet` extras are not yet exposed as separate
package outputs — they live in `pyproject.toml` and can be added when needed.

## Syncing upstream

```sh
nix flake update hyprwhspr-upstream
# review the new commit, run uv lock if pyproject.toml changed upstream,
# then nix build .#default to verify
```

## Status

Working on `x86_64-linux`. Verified end-to-end on NixOS under Hyprland:
build, model download, fixture transcription, live dictation via global
hotkey, and the GTK4 mic-osd overlay.
