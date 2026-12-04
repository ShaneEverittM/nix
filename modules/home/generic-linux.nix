# Standalone home-manager on a NON-NixOS Linux distro (Arch/CachyOS, Ubuntu, ...).
#
# Import this ONLY on hosts where some other distro owns /etc and /usr. It must never
# reach a NixOS host: targets.genericLinux exists to paper over the gap between a
# foreign distro and the Nix store, and on NixOS those same fixups are wrong (NixOS
# already sets XDG_DATA_DIRS and LOCALE_ARCHIVE correctly, and home-manager warns when
# genericLinux is enabled there).
#
# What it buys us:
#   * XDG_DATA_DIRS picks up ~/.nix-profile/share, so .desktop entries and icons from
#     Nix-installed GUI apps show up in the distro's launcher (KDE, GNOME, ...).
#   * LOCALE_ARCHIVE points at a glibc locale archive from nixpkgs, which stops the
#     "cannot change locale" warnings Nix-built binaries emit against a foreign glibc.
#   * A wrapped systemd/dbus session so `systemctl --user` sees home-manager's units.
{ lib, pkgs, ... }:
{
  targets.genericLinux.enable = true;

  # Make fonts installed through home.packages visible to non-Nix apps: this generates
  # the fontconfig files under ~/.config/fontconfig that point at the Nix profile's
  # font dirs. Needed for the shared Warp profile, which asks for JetBrains Mono by
  # name (see modules/home/warp-settings.nix).
  fonts.fontconfig.enable = true;

  # Keep Nix's bash (and the `sh` it ships) out of the profile. The profile sits ahead
  # of /usr/bin on PATH, so every `#!/usr/bin/env bash` script on the distro would run
  # under a shell whose loader never looks in /usr/lib. That breaks anything started
  # with a distro LD_PRELOAD: Steam preloads its overlay, which needs the system
  # libGL.so.1, and launch wrappers such as CachyOS's `game-performance` then die with
  # "error while loading shared libraries: libGL.so.1".
  #
  # shell.nix still manages ~/.bashrc (the Warp hook `nix develop` relies on); the
  # distro's own bash reads it, and `nix develop` brings its own bash regardless.
  programs.bash.package = null;

  # Same reasoning for the C toolchain: rust.nix installs nixpkgs' gcc so rustc has a
  # linker, which also puts cc/c++/ld and the rest of binutils ahead of the distro's.
  # A foreign distro already has a compiler, and Nix's cannot link against the
  # distro's libraries (it targets Nix's glibc), so any CMake/Meson/autotools build
  # against system packages picks it up and fails at link time. Let rustc use the
  # distro's `cc` instead. mkDefault so a host without a system compiler can opt back in.
  publicHome.rust.installLinker = lib.mkDefault false;

  # KDE keeps a cache of launcher entries (ksycoca) and decides whether to refresh it
  # from directory timestamps. Everything in the Nix store carries the same 1970
  # timestamp, so a new or changed .desktop file in the profile is not noticed and
  # never shows up in KRunner or the application menu. Rebuild the cache after each
  # activation; a no-op on desktops without KDE.
  home.activation.refreshKdeAppCache = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
    if command -v kbuildsycoca6 >/dev/null 2>&1; then
      run kbuildsycoca6 --noincremental >/dev/null 2>&1 || true
    fi
  '';

  home.packages = [
    # Must be the plain family, NOT nerd-fonts.jetbrains-mono: the Nerd Font build
    # registers its families as "JetBrainsMono Nerd Font" (no space, plus the suffix),
    # so an app asking for literal "JetBrains Mono" — as the shared Warp profile does —
    # finds nothing and silently falls back.
    pkgs.jetbrains-mono
  ];
}
