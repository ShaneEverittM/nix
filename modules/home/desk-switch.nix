# One monitor shared between two computers: a `desk-switch` command that tells the
# monitor, over DDC/CI, to show the *other* computer. Off unless a host opts in via
# publicHome.deskSwitch, since the input codes are specific to one desk.
#
# Why a command instead of the monitor's own controls: on the monitor this was written
# for (ASUS PG32UCDM) the on-screen menu is locked out for several seconds after its
# current input stops sending a picture, so "put this computer to sleep, then switch"
# means waiting. Switching *first*, while the monitor is still listening, sidesteps
# that. The monitor's built-in USB hub (keyboard, mouse) follows the selected input.
#
# The command must run on the computer the monitor is currently showing; each side
# therefore gets its own copy, pointed at the other side's input.
#   Linux: ddcutil (VCP feature 0x60, "Input Source").
#   macOS: m1ddc (Apple Silicon only).
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.publicHome.deskSwitch;
  inherit (pkgs.stdenv) isDarwin isLinux;

  input = toString cfg.input;

  deskSwitch = pkgs.writeShellApplication {
    name = "desk-switch";
    runtimeInputs = [ (if isDarwin then pkgs.m1ddc else pkgs.ddcutil) ];
    text = ''
      # usage: desk-switch [--sleep]
      #   Shows the other computer (${cfg.otherName}) on the shared monitor.
      #   --sleep  then puts this computer to sleep.
      sleep_after=0
      case "''${1:-}" in
        "") ;;
        --sleep) sleep_after=1 ;;
        *)
          echo "usage: desk-switch [--sleep]" >&2
          exit 2
          ;;
      esac

      ${
        if isDarwin then
          ''
            if ! m1ddc set input ${input} >/dev/null; then
              echo "desk-switch: the monitor did not accept the input change" >&2
              exit 1
            fi
          ''
        else
          ''
            # --noverify: once the input changes, the monitor no longer answers on this
            # cable, so the default read-back would report a failure that isn't one.
            if ! ddcutil --noverify setvcp 60 ${input}; then
              echo "desk-switch: the monitor did not accept the input change" >&2
              exit 1
            fi
          ''
      }

      if [ "$sleep_after" = 1 ]; then
        ${
          if isDarwin then
            "pmset sleepnow"
          else
            # the distro's systemctl, not one from the Nix store: it has to match the
            # running systemd
            "systemctl suspend"
        }
      fi
    '';
  };

  # Root hubs are the kernel's own devices (vendor 1d6b). With wakeup enabled on them
  # the USB controller arms "wake on connect/disconnect" for every port while the
  # system sleeps.
  udevRule = pkgs.writeText "90-usb-root-hub-wakeup.rules" ''
    # Managed from the home-manager config (modules/home/desk-switch.nix).
    # Let a USB device being plugged in (or unplugged) wake the system from sleep.
    ACTION=="add", SUBSYSTEM=="usb", DRIVER=="usb", ATTR{idVendor}=="1d6b", ATTR{bDeviceClass}=="09", ATTR{power/wakeup}="enabled"
  '';
  udevTarget = "/etc/udev/rules.d/90-usb-root-hub-wakeup.rules";
in
{
  options.publicHome.deskSwitch = {
    enable = lib.mkEnableOption "the desk-switch command for a monitor shared with another computer";

    input = lib.mkOption {
      type = lib.types.ints.u8;
      example = 15;
      description = ''
        DDC/CI input-source value (VCP feature 0x60) of the monitor input the *other*
        computer is plugged into. `ddcutil capabilities` lists the values a monitor
        accepts under "Feature: 60"; a USB-C input often shows up there without a name.
      '';
    };

    otherName = lib.mkOption {
      type = lib.types.str;
      default = "the other computer";
      example = "Laptop";
      description = "What to call the other computer in launcher entries and help text.";
    };

    wakeOnUsbConnect = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Linux only. Wake this computer from sleep when a USB device appears, so that
        the monitor's hub arriving (because the other computer ran desk-switch) wakes
        it. Needs a udev rule under /etc, which home-manager cannot install on a
        non-NixOS system: the rule is generated here and each activation prints the
        one command that installs it until it is in place.

        Side effect: unplugging a device during sleep wakes the machine as well. That
        includes moving the monitor to the other computer with the monitor's own menu
        while this one is asleep.
      '';
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        home.packages = [ deskSwitch ];
      }

      (lib.mkIf isLinux {
        xdg.desktopEntries = {
          desk-switch = {
            name = "Switch Display to ${cfg.otherName}";
            comment = "Show ${cfg.otherName} on the shared monitor";
            exec = "${deskSwitch}/bin/desk-switch";
            icon = "video-display";
            categories = [ "Utility" ];
            terminal = false;
          };
          desk-switch-sleep = {
            name = "Sleep and Switch Display to ${cfg.otherName}";
            comment = "Show ${cfg.otherName} on the shared monitor, then suspend this computer";
            exec = "${deskSwitch}/bin/desk-switch --sleep";
            icon = "system-suspend";
            categories = [ "Utility" ];
            terminal = false;
          };
        };
      })

      (lib.mkIf (isLinux && cfg.wakeOnUsbConnect) {
        home.activation.deskSwitchUdevRule = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          if ! ${pkgs.diffutils}/bin/cmp -s ${udevRule} ${udevTarget}; then
            echo "desk-switch: wake-on-USB-connect needs a udev rule that only root can install. Run:"
            echo "  sudo install -m644 ${udevRule} ${udevTarget} && sudo udevadm control --reload"
            echo "It applies from the next boot. To turn it on right away as well:"
            echo "  echo enabled | sudo tee /sys/bus/usb/devices/usb*/power/wakeup"
          fi
        '';
      })
    ]
  );
}
