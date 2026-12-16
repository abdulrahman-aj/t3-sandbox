# Host setup for NixOS, where Incus is enabled in the system config instead of
# by host/setup.sh, plus the t3-sandbox command. After a rebuild,
# `t3-sandbox up` skips host setup.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.t3-sandbox;
in
{
  options.t3-sandbox = {
    enable = lib.mkEnableOption "an Incus host for t3-sandbox";
    user = lib.mkOption {
      type = lib.types.str;
      description = "User who runs `t3-sandbox up`; joins incus-admin.";
    };
    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.callPackage ./package.nix { };
      description = "The t3-sandbox command to install.";
    };
    poolSize = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = "100GiB";
      description = ''
        Size limit of the sparse file that holds the sandbox's btrfs storage.
        null puts the storage straight on /var/lib instead, with no limit;
        /var/lib must then be btrfs.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    virtualisation.incus.enable = true;
    # Same network and profile as host/setup.sh, plus the pool it would create.
    virtualisation.incus.preseed = lib.importJSON ../host/preseed.json // {
      storage_pools = [
        {
          name = "default";
          driver = "btrfs";
          config =
            if cfg.poolSize == null then
              { source = "/var/lib/incus/storage-pools/default"; }
            else
              { size = cfg.poolSize; };
        }
      ];
    };
    # Incus on NixOS requires nftables, and instances need DHCP and DNS from
    # their bridge. The sandbox's own (host/create.sh) gets only those, so the
    # host's firewall keeps it off other services too, even if the bridge
    # isn't create.sh's.
    networking.nftables.enable = true;
    networking.firewall.trustedInterfaces = [ "incusbr0" ];
    networking.firewall.interfaces.t3-sandbox = {
      allowedUDPPorts = [
        53
        67
      ];
      allowedTCPPorts = [ 53 ];
    };
    users.users.${cfg.user}.extraGroups = [ "incus-admin" ];
    environment.systemPackages = [ cfg.package ];
    environment.etc."systemd/user-environment-generators/70-t3-sandbox-heavy".source =
      "${cfg.package}/share/t3-sandbox/host/heavy-policy.sh";
    systemd.user.services.t3-sandbox-link = {
      description = "Link T3 to sandboxes on the tailnet";
      path = [
        pkgs.bash
        pkgs.coreutils
        pkgs.curl
        pkgs.gawk
        pkgs.gnugrep
        pkgs.jq
        pkgs.openssh
        config.services.tailscale.package
      ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${pkgs.bash}/bin/bash ${cfg.package}/share/t3-sandbox/host/link.sh";
        TimeoutStartSec = "4min";
      };
    };
    systemd.user.timers.t3-sandbox-link = {
      description = "Link T3 to sandboxes every five minutes";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnStartupSec = "1min";
        OnUnitActiveSec = "5min";
      };
    };

    # package/t3-sandbox-stay-awake.service, which the other distros' packages
    # install, with store paths.
    systemd.services.t3-sandbox-stay-awake = {
      description = "Keep the host awake while a t3-sandbox runs";
      after = [ "incus.service" ];
      wantedBy = [ "multi-user.target" ];
      path = [
        config.virtualisation.incus.clientPackage
        pkgs.bash
        pkgs.gawk
      ];
      serviceConfig = {
        ExecStart = "${pkgs.bash}/bin/bash ${cfg.package}/share/t3-sandbox/host/stay-awake.sh watch";
        Restart = "on-failure";
      };
    };
  };
}
