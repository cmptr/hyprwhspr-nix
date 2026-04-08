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
          runtimeLibs = lib.makeLibraryPath [
            pkgs.portaudio
            pkgs.libpulseaudio
            pkgs.alsa-lib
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

          # Runtime PATH additions: external CLI tools the app shells out to.
          runtimePath = lib.makeBinPath [
            pkgs.wl-clipboard
            pkgs.ydotool
          ];

          # Self-locating launcher. Discovers its package root at runtime
          # ($PKG_ROOT/share/hyprwhspr) so it doesn't need the install
          # path interpolated at build time. All other env vars are
          # build-time constants from the package set above.
          launcher = pkgs.writeShellScript "hyprwhspr-launcher" ''
            set -euo pipefail

            SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
            PKG_ROOT="$(dirname "$SCRIPT_DIR")/share/hyprwhspr"
            LIB_DIR="$PKG_ROOT/lib"

            # Source tree is in /nix/store and read-only — prevent Python
            # from trying to write __pycache__ next to it.
            export PYTHONDONTWRITEBYTECODE=1

            export HYPRWHSPR_ROOT="$PKG_ROOT"
            export PYTHONPATH="$LIB_DIR''${PYTHONPATH:+:$PYTHONPATH}"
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

              install -Dm755 ${launcher} $out/bin/hyprwhspr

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
