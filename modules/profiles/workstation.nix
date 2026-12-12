{
  config,
  lib,
  pkgs,
  ...
}:

{
  options.workstation.zfs.enable = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = "Enable ZFS kernel module and userspace tooling (default: on).";
  };

  config = {
    boot = {
      supportedFilesystems = lib.mkIf config.workstation.zfs.enable [ "zfs" ];
      zfs = lib.mkIf config.workstation.zfs.enable {
        package = pkgs.zfs;
        forceImportRoot = false;
      };
    };

    hardware.enableRedistributableFirmware = true;

    # wl-clipboard: pi (and other CLI tools) shell out to wl-copy/wl-paste; KDE does not pull it in.
    environment.systemPackages = [
      pkgs.nvd
      pkgs.wl-clipboard
    ]
    ++ lib.optional config.workstation.zfs.enable config.boot.zfs.package;

    networking.networkmanager.enable = true;

    users.users.cvandesande.extraGroups = [ "networkmanager" ];

    system.autoUpgrade = {
      enable = false;
      flake = "path:/home/cvandesande/nixos-config#${config.networking.hostName}";
      dates = "daily";
      randomizedDelaySec = "45min";
      allowReboot = false;
    };

    # The flake is a path: input, so fast-forward it first; a failed pull is not fatal.
    systemd.services.nixos-upgrade.serviceConfig.ExecStartPre =
      "-${pkgs.util-linux}/bin/runuser -u cvandesande -- ${pkgs.git}/bin/git -C /home/cvandesande/nixos-config pull --ff-only";

    system.activationScripts.diffGens = ''
      (
        PATH=$PATH:${pkgs.nix}/bin
        {
          echo "===== $(date -Iseconds) ====="
          ${pkgs.nvd}/bin/nvd diff /run/current-system "$systemConfig"
          echo
        } | tee -a /var/log/nixos-upgrades.log
      )
    '';

    services = {
      fstrim.enable = false;

      logrotate.settings."/var/log/nixos-upgrades.log" = {
        frequency = "weekly";
        rotate = 8;
        compress = true;
        missingok = true;
        notifempty = true;
      };

      btrfs.autoScrub = {
        enable = true;
        interval = "monthly";
        fileSystems = [ "/" ];
      };
      btrbk.instances.home = {
        onCalendar = "daily";
        settings = {
          timestamp_format = "long";
          snapshot_preserve = "2d";
          snapshot_preserve_min = "latest";

          # btrbk requires a subvolume entry; /.snapshots is @snapshots from storage/common.nix.
          volume."/" = {
            subvolume."home" = {
              snapshot_dir = "/.snapshots";
            };
          };
        };
      };
    };
  };
}
