# Warp terminal settings, keybindings, and themes. Cross-platform (bundled via
# ./desktop.nix): Warp's config layout differs per OS, but the settings *schema* does
# not, so all platforms share one profile from ./warp-settings.nix.
#
#   macOS   settings ~/.warp/settings.toml          themes ~/.warp/themes
#           (mirrored to the OSS profile dir ~/.warp-oss/* as well)
#   Linux   settings ~/.config/warp-terminal/settings.toml
#           themes   ~/.local/share/warp-terminal/themes
#
# The optional packageSource installs a Warp build through Home Manager; leave it "none"
# unless a `warpPackages` arg is supplied by the consumer. On the public hosts Warp comes
# from Homebrew (macOS) or the distro (Linux), and Nix owns only its config.
{
  config,
  lib,
  pkgs,
  warpPackages ? { },
  ...
}:

let
  cfg = config.programs.warp;
  warpToml = pkgs.formats.toml { };
  inherit (config.lib.publicHome) sourceFile;
  mkSettings = import ./warp-settings.nix { inherit lib; };

  themeNames = [
    "jetbrains-ide-dark"
    "jetbrains-ide-light"
  ];

  # One entry per config tree Warp reads on this OS. `name` only names the generated
  # store path; the three dirs are home-relative.
  profiles =
    if pkgs.stdenv.hostPlatform.isDarwin then
      [
        {
          name = "stable";
          settings = { };
          configDir = ".warp";
          themeDir = ".warp/themes";
        }
        {
          name = "oss";
          settings = { };
          configDir = ".warp-oss";
          themeDir = ".warp-oss/themes";
        }
      ]
    else
      [
        {
          name = "linux";
          configDir = ".config/warp-terminal";
          themeDir = ".local/share/warp-terminal/themes";
          # Warp's "Use Wayland for window management" toggle. The GUI can't flip it
          # here because settings.toml is a read-only store link.
          settings.system.force_x11 = !cfg.wayland;
        }
      ];

  # Theme paths are baked into settings.toml (Warp resolves them itself, so they must be
  # absolute and profile-local), which is why settings are generated per profile rather
  # than once and reused.
  profileFiles =
    profile:
    {
      "${profile.configDir}/settings.toml" = {
        source = warpToml.generate "warp-${profile.name}-settings.toml" (mkSettings {
          themeDir = "${config.publicHome.homeDirectory}/${profile.themeDir}";
          overrides = lib.recursiveUpdate profile.settings cfg.settings;
        });
        force = true;
      };

      "${profile.configDir}/keybindings.yaml" = {
        source = sourceFile "files/warp/keybindings.yaml";
        force = true;
      };
    }
    // lib.listToAttrs (
      map (
        theme:
        lib.nameValuePair "${profile.themeDir}/${theme}.yaml" {
          source = sourceFile "files/warp/themes/${theme}.yaml";
          force = true;
        }
      ) themeNames
    );
in
{
  options.programs.warp = {
    packageSource = lib.mkOption {
      type = lib.types.enum [
        "none"
        "stable"
        "local-oss"
      ];
      default = "none";
      description = "Warp package source to install through Home Manager.";
    };

    # Typed front door for the `warpPackages` module argument (kept as the default for
    # backward compatibility with consumers passing it via extraSpecialArgs). The
    # assertion below turns the old attribute-missing eval error into a legible one.
    packages = lib.mkOption {
      type = lib.types.attrsOf lib.types.package;
      default = warpPackages;
      defaultText = lib.literalExpression "warpPackages (module argument)";
      description = "Warp packages selectable via packageSource, keyed by source name.";
    };

    settings = lib.mkOption {
      type = lib.types.attrs;
      default = { };
      description = "Warp settings attrs merged with the public defaults before TOML generation.";
    };

    wayland = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Linux only: run Warp as a native Wayland client instead of under XWayland.";
    };
  };

  config = {
    assertions = [
      {
        assertion = cfg.packageSource == "none" || cfg.packages ? ${cfg.packageSource};
        message = ''
          programs.warp.packageSource = "${cfg.packageSource}" needs a matching entry in
          programs.warp.packages (or the warpPackages extraSpecialArgs argument).
        '';
      }
    ];

    home.packages = lib.optional (cfg.packageSource != "none") cfg.packages.${cfg.packageSource};

    # Each `nh home switch` rebuilds the .app at a fresh /nix/store path, but macOS
    # keeps the icon keyed to the old path, so Finder/Dock fall back to a generic
    # folder until the app runs (the running app sets its own Dock icon directly).
    # Re-register the bundle with LaunchServices after linking to refresh the icon.
    home.activation = lib.mkIf (pkgs.stdenv.hostPlatform.isDarwin && cfg.packageSource != "none") {
      registerWarpOss = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
        app="${config.home.homeDirectory}/Applications/Home Manager Apps/WarpOss.app"
        lsregister="/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister"
        if [ -d "$app" ] && [ -x "$lsregister" ]; then
          run "$lsregister" -f "$app"
        fi
      '';
    };

    home.file = lib.mkMerge (map profileFiles profiles);
  };
}
