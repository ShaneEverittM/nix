# Platform-agnostic home-manager config, shared by every workstation host (retreat,
# personal Mac, work Mac; the rebirth server skips the bundle and takes git/shell à la
# carte). Anything here must hold on both Linux and Darwin — OS-specific bits live in
# ./linux.nix and ./darwin.nix.
#
# This module owns the `publicHome.*` option namespace: the shared modules carry
# behavior, each host (and the downstream private work repo) supplies the values
# (username, git identity, repo paths, dotfile mode, and private overlays).
#
# NOTE: keep this module free of any `nix.*` settings. The work Mac runs Determinate
# Nix (which owns Nix's own config) and consumes this module via standalone
# home-manager; managing Nix here would fight Determinate. All nix.settings/nixPath
# live in modules/nixos/* instead, which only the NixOS hosts import.
{
  config,
  lib,
  pkgs,
  pkgsUnstable ? pkgs,
  ...
}:

let
  cfg = config.publicHome;
in
{
  options.publicHome = {
    username = lib.mkOption {
      type = lib.types.str;
      default = "shane";
      description = "Login user name; also derives home.homeDirectory.";
    };

    homeDirectory = lib.mkOption {
      type = lib.types.str;
      default = if pkgs.stdenv.isDarwin then "/Users/${cfg.username}" else "/home/${cfg.username}";
      description = "Home directory. Defaults to the platform-standard path for username.";
    };

    repoRoot = lib.mkOption {
      type = lib.types.oneOf [
        lib.types.str
        lib.types.path
      ];
      default = "${cfg.homeDirectory}/.config/nix";
      description = ''
        Where this public repo is checked out on the target machine. Public hosts
        use it for live-editable dotfiles and the default hm helper.
      '';
    };

    dotfiles.mode = lib.mkOption {
      type = lib.types.enum [
        "store"
        "outOfStore"
      ];
      default = "outOfStore";
      description = "Whether public dotfiles are copied from the flake store or linked live from publicHome.repoRoot.";
    };

    nh.homeFlake = lib.mkOption {
      type = lib.types.nullOr (
        lib.types.oneOf [
          lib.types.str
          lib.types.path
        ]
      );
      default = cfg.repoRoot;
      description = ''
        Flake path exported as NH_HOME_FLAKE for nh home commands. Public hosts
        usually use publicHome.repoRoot; downstream private overlays should set
        this to their own consuming flake root.
      '';
    };
  };

  config = {
    # mkDefault, for two reasons: home-manager's NixOS module also sets
    # username/homeDirectory (at normal priority, from users.users.*), and without
    # the priority drop the NixOS hosts evaluate only while both sides happen to
    # agree; and stateVersion is inherently per-consumer — the downstream work repo
    # must be able to set its own without mkForce. 25.11 is the first-install anchor
    # for the hosts that import this bundle (retreat, both Macs); rebirth was
    # installed on 26.05 and sets its own in its assembly (it skips this bundle).
    home.username = lib.mkDefault cfg.username;
    home.homeDirectory = lib.mkDefault cfg.homeDirectory;
    home.stateVersion = lib.mkDefault "25.11";

    programs.home-manager.enable = true;
    news.display = "silent";

    # Store-vs-outOfStore dotfile source resolver, shared by the GUI modules
    # (vscode/zed/warp/jetbrains) — previously copy-pasted into each. Lives on
    # config.lib so consumers need no extra import beyond this module (which they
    # already require for the dotfiles.mode/repoRoot options it reads).
    lib.publicHome.sourceFile =
      path:
      if cfg.dotfiles.mode == "outOfStore" then
        config.lib.file.mkOutOfStoreSymlink "${toString cfg.repoRoot}/${path}"
      else
        ../.. + "/${path}";

    # mkAfter keeps ~/.local/bin last in PATH — host modules (e.g. linux.nix's VS
    # Code dir) take precedence.
    home.sessionPath = lib.mkAfter [
      "${cfg.homeDirectory}/.local/bin"
    ];

    # The cross-host shared package set: mostly stable, with a small explicit
    # unstable lane for fast-moving tools (see lib/unstable-packages.nix).
    home.packages =
      import ../../lib/packages.nix pkgs ++ import ../../lib/unstable-packages.nix pkgsUnstable;

    programs.nh = {
      enable = true;
      # nh pipes builds through nix-output-monitor. The stable build of it rejects
      # the activity type Determinate Nix emits (10113), printing a
      # "ParseNixJSONMessageError" for each one, which buries whatever activation
      # prints afterwards. The nixpkgs-unstable build of the same version parses
      # them. Drop the override once stable carries the fix.
      package = pkgs.nh.override {
        inherit (pkgsUnstable) nix-output-monitor;
      };
    }
    // lib.optionalAttrs (cfg.nh.homeFlake != null) {
      homeFlake = toString cfg.nh.homeFlake;
    };
  };
}
