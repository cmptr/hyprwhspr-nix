{ self }:
{ config, lib, pkgs, ... }:

let
  cfg = config.services.hyprwhspr;
in
{
  options.services.hyprwhspr = {
    enable = lib.mkEnableOption "hyprwhspr speech-to-text user daemon";

    package = lib.mkOption {
      type = lib.types.package;
      default = self.packages.${pkgs.system}.default;
      defaultText = lib.literalExpression "hyprwhspr-nix.packages.\${system}.default";
      description = ''
        The hyprwhspr package to install. Defaults to this flake's
        `packages.default`, which includes the `mic-osd` extra.
      '';
    };

    autoStart = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Whether to start hyprwhspr automatically when the user's
        graphical session comes up. Set to `false` if you prefer to
        start it manually with `systemctl --user start hyprwhspr`.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    # Make the binary available on PATH for interactive use
    # (`hyprwhspr status`, `hyprwhspr model download …`, etc.).
    environment.systemPackages = [ cfg.package ];

    # User systemd unit. Mirrors upstream's template but with the
    # ExecStart pinned to the Nix store path of the launcher and a
    # bash-from-nixpkgs wait loop for the Wayland socket. ydotool is
    # a hard runtime dep of paste injection but lives in a separate
    # service the user must enable themselves (programs.ydotool.enable
    # on system-level, or their own user unit) — we don't pull it in
    # here because that's a system-policy decision.
    systemd.user.services.hyprwhspr = {
      description = "hyprwhspr stt";
      documentation = [ "https://github.com/goodroot/hyprwhspr" ];

      partOf = [ "graphical-session.target" ];
      after = [ "graphical-session.target" "pipewire.service" ];
      wants = [ "pipewire.service" "wireplumber.service" ];
      wantedBy = lib.optionals cfg.autoStart [ "graphical-session.target" ];

      serviceConfig = {
        Type = "simple";
        # Wait up to 15s for the wayland socket to appear before the
        # daemon tries to register the global shortcut hook.
        ExecStartPre = "${pkgs.bash}/bin/bash -lc 'for i in $(seq 1 60); do ls \"$XDG_RUNTIME_DIR\"/wayland-* >/dev/null 2>&1 && exit 0; sleep 0.25; done; echo \"Wayland socket not found\"; exit 1'";
        ExecStart = "${cfg.package}/bin/hyprwhspr";
        Restart = "on-failure";
        RestartSec = 2;
        StandardOutput = "journal";
        StandardError = "journal";
      };

      environment = {
        PYTHONUNBUFFERED = "1";
      };
    };
  };
}
