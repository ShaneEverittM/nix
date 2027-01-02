# The modpacks retreat serves. Everything mechanical lives next door: ./service.nix is
# what runs inside each pack's microVM (units, readiness probe, sandboxing, snapshot
# hooks), ./host.nix is what stays outside it (storage, snapshots), and
# ../gameservers.nix is the VM, network and on/off machinery shared with other games.
# This file is only which packs exist and what is different about each.
#
# THE PORT DECIDES WHO CAN RUN TOGETHER. Packs declaring the same port share one network
# slot (one tap, one guest address, one forward from the host), so starting one stops the
# other and players keep one address whichever is up:
#     gameserver enable craftoria # stops and disables ftb-evolution-2, starts craftoria
# A pack with its own port gets its own slot and runs alongside. That is atm10, on 25566;
# an SRV record (_minecraft._tcp.<name>) is what spares its players typing the port. Slots
# are numbered by port, lowest first, so give a new pack a port above the existing ones or
# the running guests' addresses shift under them until they are restarted.
#
# Two packs plus Enshrouded (../enshrouded.nix) add up to 28 GiB of guest RAM on a 32 GB
# box, so all three at once relies on swap when they are busy.
#
# `memory` is the guest's RAM and must track -Xmx in the pack's user_jvm_args.txt; see
# the option in ./options.nix before changing either.
{ pkgs, ... }:

let
  dirs = import ./paths.nix;
in
{
  imports = [ ./host.nix ];

  publicMinecraft.servers = {
    # FTB Evolution 2: Minecraft 26.1.2 on NeoForge 26.1.2.x, Java 25. The current
    # daily-driver pack, so it holds the default port.
    #
    # FTB publishes no server zip: the pack is installed with FTB's own server installer
    # (pack ID 135), run with -no-java since the JRE comes from here. See the README.
    ftb-evolution-2 = {
      description = "Minecraft server (FTB Evolution 2, NeoForge 26.1.2)";
      serverDir = dirs.ftb-evolution-2;
      jre = pkgs.jdk25_headless;
      port = 25565;
      rconPort = 25575;
      # -Xmx8192M, as the installer writes it (FTB's recommended figure)
      memory = 11264;
      autoStart = true;
    };

    # All the Mods 10: Minecraft 1.21.1 on NeoForge 21.1.x, Java 21. On its own port, so it
    # runs alongside the daily driver instead of replacing it.
    #
    # ATM10 is where the THP-vs-G1 hazard in ./service.nix was first diagnosed (a G1
    # SIGSEGV in G1RegionMarkStatsCache on Java 21) -- the tmpfiles rule that forces
    # madvise is, historically, this pack's bug fix.
    atm10 = {
      description = "Minecraft server (All the Mods 10, NeoForge 1.21.1)";
      serverDir = dirs.atm10;
      jre = pkgs.jdk21_headless;
      port = 25566;
      rconPort = 25575;
      # -Xmx8G
      memory = 11264;
      autoStart = true;
    };

    # Craftoria 2: NeoForge 26.1.2.76, Java 25. Disabled by default, not retired -- the
    # world is live and worth keeping, which is why it stays in the btrbk timeline
    # whether or not it is running (the freeze hook no-ops on a stopped guest, and a
    # stopped server has already flushed on SIGTERM).
    craftoria = {
      description = "Minecraft server (Craftoria 2, NeoForge 26.1.2.76)";
      serverDir = dirs.craftoria;
      jre = pkgs.jdk25_headless;
      port = 25565;
      rconPort = 25575;
      # -Xmx5G
      memory = 8192;
      autoStart = false;
    };
  };
}
