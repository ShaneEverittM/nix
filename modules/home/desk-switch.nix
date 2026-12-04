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
#
# Waking the other computer (wakePeer): if it is asleep when the monitor arrives, the
# monitor finds no picture, drops into standby and takes its hub with it, and the
# computer, once woken, sees no display until something prods it. Waking it *first*
# avoids that: with wakePeer on, desk-switch sends a Wake-on-LAN packet, waits a
# moment, and only then switches. (Waking on the hub appearing does not work: this
# monitor never attaches its hub to a sleeping computer, so there is no USB event.)
#
# A Wake-on-LAN packet is addressed by hardware (MAC) address, not by name: a sleeping
# computer has no IP stack to answer for its name, and the network adapter only
# recognises its own MAC repeated in the packet. So wakePeer.host is used the other
# way round: whenever desk-switch runs while the other computer is awake, it looks
# that name up, reads the MAC from this computer's neighbour (ARP) table and remembers
# it in wakePeer.macAddressFile. Later runs, with the other computer asleep, use the
# remembered address. Both computers must be on the same network segment.
# The receiving side has to allow it, which is a system setting outside home-manager:
#   NetworkManager:  nmcli connection modify <name> 802-3-ethernet.wake-on-lan magic
#   macOS:           System Settings -> Battery/Energy -> "Wake for network access"
# and, on a PC, possibly a firmware option for waking from the network adapter.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.publicHome.deskSwitch;
  inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux;

  input = toString cfg.input;

  deskSwitch = pkgs.writeShellApplication {
    name = "desk-switch";
    runtimeInputs = [
      (if isDarwin then pkgs.m1ddc else pkgs.ddcutil)
    ]
    ++ lib.optionals cfg.wakePeer.enable [
      pkgs.coreutils
      pkgs.gawk
      pkgs.wakeonlan
    ];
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

      ${lib.optionalString cfg.wakePeer.enable ''
        # Wake the other computer before the monitor arrives there.
        mac_file=${lib.escapeShellArg cfg.wakePeer.macAddressFile}
        peer_awake=0
        ${lib.optionalString (cfg.wakePeer.host != null) ''
          # If it answers, it is awake: note its hardware address for the day it isn't.
          # (ping and the neighbour-table tools are the system's own.)
          peer=${lib.escapeShellArg cfg.wakePeer.host}
          if ping -c 1 ${if isDarwin then "-t" else "-W"} 1 "$peer" >/dev/null 2>&1; then
            peer_awake=1
            ${
              if isDarwin then
                ''
                  # "? (192.0.2.7) at 8:bf:b8:0:ac:48 on en0 ..." (octets not zero-padded)
                  seen="$(arp -n "$peer" 2>/dev/null | awk '{ print $4 }' || true)"
                ''
              else
                ''
                  # "192.0.2.7 dev eno1 lladdr 08:bf:b8:00:ac:48 REACHABLE"
                  peer_ip="$(getent ahostsv4 "$peer" | awk 'NR == 1 { print $1 }' || true)"
                  seen="$(ip -4 neigh show "$peer_ip" 2>/dev/null |
                    awk '{ for (i = 1; i < NF; i++) if ($i == "lladdr") print $(i + 1) }' || true)"
                ''
            }
            seen="$(printf '%s\n' "$seen" | awk -F: 'NF == 6 {
              for (i = 1; i <= NF; i++) printf "%s%s", (i > 1 ? ":" : ""), (length($i) == 1 ? "0" $i : $i)
              print ""
            }')"
            if [[ "$seen" =~ ^([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}$ ]]; then
              mkdir -p "$(dirname "$mac_file")"
              printf '%s\n' "$seen" > "$mac_file"
            fi
          fi
        ''}
        if [ "$peer_awake" = 1 ]; then
          : # already awake, nothing to wait for
        elif [ -r "$mac_file" ]; then
          mac="$(tr -d '[:space:]' < "$mac_file")"
          if wakeonlan "$mac" >/dev/null; then
            ${
              if cfg.wakePeer.host != null then
                ''
                  # Switch only once it answers: its network comes back several seconds
                  # after it wakes, and by then its graphics are up to notice the monitor.
                  waited=0
                  until ping -c 1 ${if isDarwin then "-t" else "-W"} 1 "$peer" >/dev/null 2>&1; do
                    waited=$((waited + 1))
                    if [ "$waited" -ge ${toString cfg.wakePeer.timeoutSeconds} ]; then
                      echo "desk-switch: ${cfg.otherName} did not answer within ${toString cfg.wakePeer.timeoutSeconds} s; switching anyway" >&2
                      break
                    fi
                    # a ping that fails at once (name not resolving yet) must not spin
                    sleep 1
                  done
                ''
              else
                "sleep ${toString cfg.wakePeer.delaySeconds}"
            }
          else
            echo "desk-switch: could not send the wake-up packet to $mac; switching anyway" >&2
          fi
        else
          echo "desk-switch: ${cfg.otherName}'s hardware address is not known yet, so it is not being woken." >&2
          ${
            if cfg.wakePeer.host != null then
              ''echo "             It is learned the first time desk-switch runs while ${cfg.otherName} is awake." >&2''
            else
              ''echo "             Put its network adapter's MAC address in $mac_file." >&2''
          }
        fi
      ''}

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
        # Let the monitor finish leaving first. Its USB hub detaches and its display
        # disconnects a few seconds after the switch; if that lands while the computer
        # is half-way into sleep it can abort the sleep or upset the graphics driver.
        sleep ${toString cfg.sleepDelaySeconds}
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

    sleepDelaySeconds = lib.mkOption {
      type = lib.types.ints.unsigned;
      default = 6;
      description = ''
        With `--sleep`, how long to wait between switching the monitor and putting this
        computer to sleep, so the monitor's USB hub and display have finished
        disconnecting before the sleep starts.
      '';
    };

    wakePeer = {
      enable = lib.mkEnableOption "sending a Wake-on-LAN packet to the other computer before switching";

      host = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "desktop.local";
        description = ''
          Name or IPv4 address of the other computer on the local network. Used to
          learn its MAC address automatically: each time desk-switch runs and this
          host answers a ping, its address is read from the neighbour table and saved
          to `macAddressFile`. A host that answers is also taken to be awake, so no
          wake-up packet is sent and there is no delay. With `null`, put the MAC
          address in `macAddressFile` by hand.
        '';
      };

      macAddressFile = lib.mkOption {
        type = lib.types.str;
        default = "${config.xdg.stateHome}/desk-switch/peer-mac";
        defaultText = lib.literalExpression ''"''${config.xdg.stateHome}/desk-switch/peer-mac"'';
        description = ''
          File holding the MAC address of the other computer's network adapter, which
          is what a Wake-on-LAN packet has to carry. Written by desk-switch when
          `host` is set. Deliberately a file outside this repository, not an option
          value: a hardware address does not belong in a public flake.
        '';
      };

      timeoutSeconds = lib.mkOption {
        type = lib.types.ints.positive;
        default = 30;
        description = ''
          With `host` set: after the wake-up packet, how long to wait for the other
          computer to answer a ping before switching the monitor regardless.
        '';
      };

      delaySeconds = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = 12;
        description = ''
          Without `host`: fixed wait after the wake-up packet before switching the
          monitor, so the other computer is awake and can detect the display when it
          arrives. A desktop PC can need ten seconds or so to resume.
        '';
      };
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
    ]
  );
}
