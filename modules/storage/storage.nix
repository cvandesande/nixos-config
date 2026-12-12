# One disk module for the whole fleet: the layout is data (mode + device
# nodes) instead of an import-time function call, so host configs diff cleanly
# and nixos-option can explain them. All content comes from common.nix.

{ config, lib, ... }:

let
  cfg = config.storage.layout;

  # types.path so hosts can write /dev/... literals; the check is only there
  # to catch stray relative paths at eval time.
  devType = lib.types.addCheck lib.types.path
    (p: lib.hasPrefix "/dev/" (toString p));

  # Only explicitly-set values are forwarded; anything left at null falls
  # through to common.nix, which holds the defaults -- set once, everywhere.
  overrides = lib.filterAttrs (_: v: v != null) {
    encryptedName = cfg.encryptedName;
    allowDiscards = cfg.allowDiscards;
    btrfsMountOptions = cfg.btrfsMountOptions;
    swapRandomEncryption = cfg.swapRandomEncryption;
    swapPriority = cfg.swapPriority;
    swapDiscardPolicy = cfg.swapDiscardPolicy;
  };

  c = import ./common.nix overrides;
in
{
  options.storage.layout = with lib.types; {
    mode = lib.mkOption {
      type = enum [ "wholeDisk" "freePartitions" ];
      description = ''
        wholeDisk: disko owns the entire GPT table (wipes everything on the
        disk). freePartitions: format only pre-existing partition nodes and
        leave the partition table untouched (the nomad dual-boot layout).
      '';
    };

    device = lib.mkOption {
      type = nullOr devType;
      default = null;
      example = "/dev/nvme0n1";
      description = "Whole disk to own in wholeDisk mode; use a by-path node so the drive serial stays out of this public repo.";
    };

    espDevice = lib.mkOption {
      type = nullOr devType;
      default = null;
      example = "/dev/nvme0n1p5";
      description = "Existing partition to format as the NixOS ESP in freePartitions mode.";
    };

    luksDevice = lib.mkOption {
      type = nullOr devType;
      default = null;
      example = "/dev/nvme0n1p6";
      description = "Existing partition to luksFormat in freePartitions mode.";
    };

    swapDevice = lib.mkOption {
      type = nullOr devType;
      default = null;
      example = "/dev/nvme0n1p7";
      description = "Existing partition to mkswap in freePartitions mode.";
    };

    espSize = lib.mkOption {
      type = str;
      default = "1G";
      apply = toString;
      description = "ESP size in wholeDisk mode; sized for full UKIs on the ESP (see secure-boot-luks.nix).";
    };

    swapSize = lib.mkOption {
      type = str;
      default = "8G";
      apply = toString;
      description = ''
        In wholeDisk mode: size of the swap slice anchored at the end of the
        disk (LUKS ends at -swapSize). Unused in freePartitions mode, where
        the swap partition was sized when it was created by hand.
      '';
    };

    encryptedName = lib.mkOption { type = nullOr str; default = null; description = "Mapper name of the LUKS container; secure-boot-luks.nix pins its crypttab options to 'crypted'."; };
    allowDiscards = lib.mkOption { type = nullOr bool; default = null; description = "TRIM through LUKS."; };
    btrfsMountOptions = lib.mkOption { type = nullOr (listOf str); default = null; description = "Mount options for the main subvolumes."; };
    swapRandomEncryption = lib.mkOption { type = nullOr bool; default = null; description = "Random-key swap; breaks hibernate-resume across a reboot."; };
    swapPriority = lib.mkOption { type = nullOr int; default = null; description = "Swap priority."; };
    swapDiscardPolicy = lib.mkOption { type = nullOr (enum [ "once" "persist" "both" ]); default = null; description = "Swap discard policy."; };
  };

  config = lib.mkMerge [
    {
      # Assertions rather than type-level trickery: a wrong mode/node combo
      # should fail with a sentence, not a matcher dump.
      assertions = [
        {
          assertion = cfg.mode == "wholeDisk" -> cfg.device != null;
          message = "storage.layout.device must be set when storage.layout.mode = \"wholeDisk\".";
        }
        {
          assertion = cfg.mode == "freePartitions" ->
            cfg.espDevice != null && cfg.luksDevice != null && cfg.swapDevice != null;
          message = "storage.layout.{espDevice,luksDevice,swapDevice} must all be set when storage.layout.mode = \"freePartitions\".";
        }
      ];
    }

    # Unchanged GPT shape from the single-file layout: existing nuc/liltig disks
    # resolve and re-mount through disko without any reformat.
    (lib.mkIf (cfg.mode == "wholeDisk") {
      disko.devices.disk.main = {
        type = "disk";
        device = toString cfg.device;

        content = {
          type = "gpt";

          partitions = {
            ESP = {
              size = cfg.espSize;
              type = "EF00";
              content = c.espContent;
            };

            luks = {
              end = "-${cfg.swapSize}";
              content = c.luksContent;
            };

            swap = {
              size = "100%";
              content = c.swapContent;
            };
          };
        };
      };
    })

    # Each entry names an existing node, so format mode never runs mklabel and
    # the Windows partitions survive untouched. Set PARTLABELs with sgdisk
    # --change-name to match what secure-boot-luks.nix expects for swap.
    (lib.mkIf (cfg.mode == "freePartitions") {
      disko.devices.disk = {
        esp = {
          device = toString cfg.espDevice;
          content = c.espContent;
        };

        luks = {
          device = toString cfg.luksDevice;
          content = c.luksContent;
        };

        swap = {
          device = toString cfg.swapDevice;
          content = c.swapContent;
        };
      };
    })
  ];
}
