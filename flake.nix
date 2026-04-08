{
  description = "hyprwhspr-nix — thin Nix overlay on goodroot/hyprwhspr (uv + uv2nix)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    pyproject-nix = {
      url = "github:pyproject-nix/pyproject.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    uv2nix = {
      url = "github:pyproject-nix/uv2nix";
      inputs.pyproject-nix.follows = "pyproject-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    pyproject-build-systems = {
      url = "github:pyproject-nix/build-system-pkgs";
      inputs.pyproject-nix.follows = "pyproject-nix";
      inputs.uv2nix.follows = "uv2nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Upstream hyprwhspr source — pinned, fetched as a non-flake input so
    # `flake.lock` records the exact rev + narHash. Sync upstream with:
    #   nix flake update hyprwhspr-upstream
    hyprwhspr-upstream = {
      url = "github:goodroot/hyprwhspr/2fbbd7620e6daa5fcd5bcc9049ea6560531ea692";
      flake = false;
    };
  };

  outputs =
    { self
    , nixpkgs
    , pyproject-nix
    , uv2nix
    , pyproject-build-systems
    , hyprwhspr-upstream
    }:
    let
      inherit (nixpkgs) lib;

      forAllSystems = lib.genAttrs [ "x86_64-linux" "aarch64-linux" ];

      mkForSystem = system:
        let
          pkgs = nixpkgs.legacyPackages.${system};

          # Use a Nix-provided CPython matching .python-version. This is the
          # only "system" Python in play and it lives in the Nix store, not
          # /usr/bin — so it's still hermetic.
          python = pkgs.python313;

          # Load the uv workspace from the repo root.
          workspace = uv2nix.lib.workspace.loadWorkspace {
            workspaceRoot = ./.;
          };

          # Base overlay derived from uv.lock. Prefer wheels where available
          # (faster builds, fewer C-extension surprises). Packages without
          # wheels (dbus-python, possibly pywhispercpp) fall back to sdist
          # and are fixed up in `pyprojectOverrides` below.
          overlay = workspace.mkPyprojectOverlay {
            sourcePreference = "wheel";
          };

          # Project-level overrides: inject the system C libraries that
          # C-extension packages need at build and/or runtime.
          pyprojectOverrides = final: prev: {

            # dbus-python has no wheels — always builds from sdist against
            # system libdbus + glib headers. Recent releases use meson.
            dbus-python = prev.dbus-python.overrideAttrs (old: {
              nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [
                pkgs.pkg-config
                pkgs.meson
                pkgs.ninja
                pkgs.cmake
              ];
              buildInputs = (old.buildInputs or [ ]) ++ [
                pkgs.dbus
                pkgs.dbus.dev
                pkgs.glib
              ];
            });

            # pywhispercpp builds whisper.cpp via scikit-build-core/CMake.
            # Needs cmake + a C++ compiler at build time.
            pywhispercpp = prev.pywhispercpp.overrideAttrs (old: {
              nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [
                pkgs.cmake
                pkgs.ninja
                pkgs.pkg-config
              ];
              # Don't let CMake try to fetch dependencies from the network.
              dontUseCmakeConfigure = true;
            });

            # PyGObject builds via meson — needs the full meson toolchain
            # plus glib + gobject-introspection headers.
            pygobject = prev.pygobject.overrideAttrs (old: {
              nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [
                pkgs.pkg-config
                pkgs.meson
                pkgs.ninja
                pkgs.cmake
              ];
              buildInputs = (old.buildInputs or [ ]) ++ [
                pkgs.glib
                pkgs.gobject-introspection
                pkgs.cairo
                pkgs.libffi
              ];
            });

            # pycairo also builds via meson and needs the cairo library.
            pycairo = prev.pycairo.overrideAttrs (old: {
              nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [
                pkgs.pkg-config
                pkgs.meson
                pkgs.ninja
              ];
              buildInputs = (old.buildInputs or [ ]) ++ [
                pkgs.cairo
              ];
            });

            # ─── ctypes find_library workarounds ────────────────────────
            # Several pure-Python libraries that load shared objects via
            # ctypes use `ctypes.util.find_library`, which on Linux glibc
            # subprocess-shells to `gcc` and `ldconfig` and does NOT honor
            # LD_LIBRARY_PATH. Our NixOS module installs a user systemd
            # unit whose PATH is the locked-down NixOS systemd default
            # (coreutils + findutils + grep + sed + systemd) — no gcc, no
            # populated ldconfig cache. So `find_library` returns None for
            # every candidate and the libraries fail to load even though
            # libportaudio / libudev are reachable via LD_LIBRARY_PATH.
            #
            # The fix is to patch each library's loader file to inject the
            # absolute Nix store path of its target shared object,
            # bypassing find_library entirely. The patch is applied at
            # build time via substituteInPlace in postInstall, so the
            # runtime never depends on what's on PATH.

            sounddevice = prev.sounddevice.overrideAttrs (old: {
              postInstall = (old.postInstall or "") + ''
                site_packages_file=$(find $out -path '*/site-packages/sounddevice.py' | head -n1)
                if [ -z "$site_packages_file" ]; then
                  echo "sounddevice override: could not locate sounddevice.py" >&2
                  exit 1
                fi
                substituteInPlace "$site_packages_file" \
                  --replace-fail \
                  "        _libname = _find_library(_libname)" \
                  "        _libname = '${pkgs.portaudio}/lib/libportaudio.so.2' if _libname == 'portaudio' else _find_library(_libname)"
              '';
            });

            pyudev = prev.pyudev.overrideAttrs (old: {
              postInstall = (old.postInstall or "") + ''
                utils_file=$(find $out -path '*/site-packages/pyudev/_ctypeslib/utils.py' | head -n1)
                if [ -z "$utils_file" ]; then
                  echo "pyudev override: could not locate _ctypeslib/utils.py" >&2
                  exit 1
                fi
                substituteInPlace "$utils_file" \
                  --replace-fail \
                  "    library_name = find_library(name)" \
                  "    library_name = '${pkgs.systemd}/lib/libudev.so.1' if name == 'udev' else find_library(name)"
              '';
            });

            # evdev's setup.py hardcodes /usr/include/linux when looking
            # for kernel headers and ignores CFLAGS. Patch the path to
            # point at the Nix-provided linuxHeaders.
            evdev = prev.evdev.overrideAttrs (old: {
              nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [
                pkgs.pkg-config
              ];
              buildInputs = (old.buildInputs or [ ]) ++ [
                pkgs.linuxHeaders
              ];
              postPatch = (old.postPatch or "") + ''
                substituteInPlace setup.py \
                  --replace-quiet "/usr/include" "${pkgs.linuxHeaders}/include"
              '';
            });
          };

          # Compose the python package set from:
          #   1. pyproject-nix's base build infrastructure
          #   2. build-system-pkgs (provides hatchling, setuptools, etc.)
          #   3. our uv.lock-derived overlay
          #   4. our project-specific C-extension fixes
          pythonSet =
            (pkgs.callPackage pyproject-nix.build.packages {
              inherit python;
            }).overrideScope (
              lib.composeManyExtensions [
                pyproject-build-systems.overlays.default
                overlay
                pyprojectOverrides
              ]
            );

          # Build the virtual env including the `mic-osd` extra by default.
          # The project itself is non-package (`[tool.uv] package = false`),
          # so we list its extras directly.
          venv = pythonSet.mkVirtualEnv "hyprwhspr-env" {
            hyprwhspr-nix = [ "mic-osd" ];
          };

          # Runtime library search path for ctypes-loaded shared objects:
          #   - libportaudio (sounddevice)
          #   - libpulse (pulsectl)
          #   - libasound (sounddevice fallback)
          #   - libudev (pyudev — used by the device hotplug monitor)
          runtimeLibs = lib.makeLibraryPath [
            pkgs.portaudio
            pkgs.libpulseaudio
            pkgs.alsa-lib
            pkgs.systemd
          ];

          # GI typelib search path for PyGObject (mic-osd uses GTK4 +
          # gtk4-layer-shell). Each package contributes
          # `lib/girepository-1.0/*.typelib`.
          typelibPath = lib.makeSearchPathOutput "lib" "lib/girepository-1.0" [
            pkgs.glib
            pkgs.gobject-introspection
            pkgs.gtk4
            pkgs.gtk4-layer-shell
            pkgs.pango
            pkgs.gdk-pixbuf
            pkgs.cairo
            pkgs.graphene
            pkgs.harfbuzz
          ];

          # Runtime PATH additions: external CLI tools the app shells out
          # to. These have to be on $PATH inside the systemd unit, which
          # otherwise gets only the locked-down NixOS systemd default
          # (coreutils + findutils + grep + sed + systemd).
          #
          #   - wl-clipboard: wl-copy / wl-paste for clipboard injection
          #   - ydotool:      synthetic keystrokes (paste fallback)
          #   - pulseaudio:   provides `pactl`, used by upstream to query
          #                   the default source. Works fine alongside
          #                   PipeWire — we only need the client tool.
          runtimePath = lib.makeBinPath [
            pkgs.wl-clipboard
            pkgs.ydotool
            pkgs.pulseaudio
          ];

          # Self-locating launcher. The canonical install location is
          # $out/share/hyprwhspr/bin/hyprwhspr; $out/bin/hyprwhspr is a
          # symlink into that path. `readlink -f` resolves the symlink
          # before we compute SCRIPT_DIR, so PKG_ROOT is always
          # $out/share/hyprwhspr regardless of which path was invoked.
          launcher = pkgs.writeShellScript "hyprwhspr-launcher" ''
            set -euo pipefail

            SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
            PKG_ROOT="$(dirname "$SCRIPT_DIR")"
            LIB_DIR="$PKG_ROOT/lib"

            # Development override: if HYPRWHSPR_DEV_ROOT points at a
            # local upstream clone with a valid lib/cli.py, use that as
            # the source tree instead of the read-only store copy. The
            # nix-built venv is still used for dependencies, so this
            # only swaps Python *source* files — perfect for iterating
            # on upstream code without a flake rebuild.
            if [[ -n "''${HYPRWHSPR_DEV_ROOT:-}" && -f "$HYPRWHSPR_DEV_ROOT/lib/cli.py" ]]; then
              PKG_ROOT="$HYPRWHSPR_DEV_ROOT"
              LIB_DIR="$PKG_ROOT/lib"
            fi

            # Strict Python environment isolation. The promise of this
            # package is "no system Python anywhere"; that includes not
            # accidentally inheriting modules from the user's shell env.
            #   - PYTHONPATH overwritten (not prepended) so user state can't shadow our deps
            #   - PYTHONHOME / PYTHONSTARTUP unset so the interpreter ignores user overrides
            #   - PYTHONNOUSERSITE=1 so ~/.local/lib/python*/site-packages is skipped
            #   - PYTHONDONTWRITEBYTECODE=1 because the source tree is read-only
            export PYTHONPATH="$LIB_DIR"
            unset PYTHONHOME PYTHONSTARTUP
            export PYTHONNOUSERSITE=1
            export PYTHONDONTWRITEBYTECODE=1

            export HYPRWHSPR_ROOT="$PKG_ROOT"
            export GI_TYPELIB_PATH="${typelibPath}''${GI_TYPELIB_PATH:+:$GI_TYPELIB_PATH}"
            export LD_LIBRARY_PATH="${runtimeLibs}''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
            export PATH="${runtimePath}''${PATH:+:$PATH}"

            PY="${venv}/bin/python"

            # Subcommand routing — mirrors upstream bin/hyprwhspr.
            case "''${1:-}" in
              -h|--help|help)
                exec "$PY" "$LIB_DIR/cli.py" --help
                ;;
              setup|install|config|waybar|systemd|status|model|validate|uninstall|backend|state|mic-osd|keyboard|record|test)
                exec "$PY" "$LIB_DIR/cli.py" "$@"
                ;;
              *)
                exec "$PY" "$LIB_DIR/main.py" "$@"
                ;;
            esac
          '';

          # Package output: a writable copy of upstream's source tree with
          # local patches applied + the launcher in $out/bin/hyprwhspr.
          # We can't point PYTHONPATH at the raw github fetch because we
          # need to substitute upstream's hardcoded `/usr/bin/python3`
          # references — those are read-only in /nix/store.
          hyprwhspr = pkgs.stdenv.mkDerivation {
            pname = "hyprwhspr";
            version = "unstable-2026-04-06";
            src = hyprwhspr-upstream;

            dontConfigure = true;
            dontBuild = true;

            installPhase = ''
              runHook preInstall

              mkdir -p $out/share/hyprwhspr $out/bin
              cp -r . $out/share/hyprwhspr/
              chmod -R u+w $out/share/hyprwhspr

              # Upstream hardcodes /usr/bin/python3 when spawning the
              # mic-osd visualizer subprocess (lib/mic_osd/runner.py).
              # That breaks the OSD on any system where Python isn't at
              # that path — including NixOS. Replace with our venv's
              # interpreter so the spawned subprocess inherits the same
              # Python environment as the parent.
              substituteInPlace $out/share/hyprwhspr/lib/mic_osd/runner.py \
                --replace-fail "'/usr/bin/python3'" "'${venv}/bin/python'"

              # Upstream's systemd unit template references /bin/bash
              # for ExecStartPre / ExecStopPost. /bin/bash doesn't exist
              # on NixOS. Patch the template so `hyprwhspr systemd
              # install` produces a unit that actually starts.
              substituteInPlace $out/share/hyprwhspr/config/systemd/hyprwhspr.service \
                --replace-fail "/bin/bash" "${pkgs.bash}/bin/bash"

              # Replace upstream's bash launcher with ours. Upstream's
              # script searches for a system Python and a venv at
              # ~/.local/share/hyprwhspr/venv — neither is correct on
              # Nix. Putting our launcher at the canonical location
              # also makes `hyprwhspr systemd install` (which writes a
              # unit with ExecStart=$HYPRWHSPR_ROOT/bin/hyprwhspr) work
              # without further patching.
              install -Dm755 ${launcher} $out/share/hyprwhspr/bin/hyprwhspr

              # Expose the same launcher on the package's PATH via a
              # relative symlink. `readlink -f` in the launcher resolves
              # this back to the canonical path so SCRIPT_DIR is stable.
              ln -s ../share/hyprwhspr/bin/hyprwhspr $out/bin/hyprwhspr

              runHook postInstall
            '';

            meta = {
              description = "Ferocious speech-to-text for Linux (Nix overlay on goodroot/hyprwhspr)";
              homepage = "https://github.com/cmptr/hyprwhspr-nix";
              mainProgram = "hyprwhspr";
              platforms = pkgs.lib.platforms.linux;
            };
          };
        in
        {
          inherit pkgs python venv hyprwhspr typelibPath runtimeLibs runtimePath;
        };
    in
    {
      packages = forAllSystems (system:
        let s = mkForSystem system; in {
          default = s.hyprwhspr;
          venv = s.venv;
        });

      # Declarative install paths for Nix users. The imperative
      # `hyprwhspr systemd install` flow still works as a fallback, but
      # these modules are the idiomatic way to ship the user unit.
      nixosModules.default = import ./nix/nixos-module.nix { inherit self; };
      homeManagerModules.default = import ./nix/home-manager-module.nix { inherit self; };

      devShells = forAllSystems (system:
        let s = mkForSystem system; in {
          default = s.pkgs.mkShell {
            packages = [ s.venv s.pkgs.uv ];
            env = {
              HYPRWHSPR_ROOT = "${hyprwhspr-upstream}";
              GI_TYPELIB_PATH = s.typelibPath;
              LD_LIBRARY_PATH = s.runtimeLibs;
              # Tell uv not to try to manage Python in the dev shell — Nix
              # already provides it.
              UV_PYTHON_DOWNLOADS = "never";
              UV_PYTHON_PREFERENCE = "only-system";
            };
            shellHook = ''
              export PYTHONPATH="${hyprwhspr-upstream}/lib''${PYTHONPATH:+:$PYTHONPATH}"
              echo "hyprwhspr-nix dev shell"
              echo "  upstream: ${hyprwhspr-upstream}"
              echo "  venv:     ${s.venv}"
            '';
          };
        });
    };
}
