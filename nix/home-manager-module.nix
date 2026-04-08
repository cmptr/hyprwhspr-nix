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
    home.packages = [ cfg.package ];

    # home-manager uses systemd-style PascalCase keys, unlike the
    # NixOS module which uses nix camelCase. The unit body itself is
    # equivalent.
    systemd.user.services.hyprwhspr = {
      Unit = {
        Description = "hyprwhspr stt";
        Documentation = "https://github.com/goodroot/hyprwhspr";
        PartOf = [ "graphical-session.target" ];
        After = [ "graphical-session.target" "pipewire.service" ];
        Wants = [ "pipewire.service" "wireplumber.service" ];
      };

      Service = {
        Type = "simple";
        ExecStartPre = "${pkgs.bash}/bin/bash -lc 'for i in $(seq 1 60); do ls \"$XDG_RUNTIME_DIR\"/wayland-* >/dev/null 2>&1 && exit 0; sleep 0.25; done; echo \"Wayland socket not found\"; exit 1'";
        ExecStart = "${cfg.package}/bin/hyprwhspr";
        Restart = "on-failure";
        RestartSec = 2;
        Environment = "PYTHONUNBUFFERED=1";
      };

      Install = lib.mkIf cfg.autoStart {
        WantedBy = [ "graphical-session.target" ];
      };
    };
  };
}
