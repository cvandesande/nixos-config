# The knobs both disk layouts must agree on live here only; storage.nix picks
# a layout and pulls these content blocks from here, so a single-boot and a
# dual-boot host never drift on subvolumes, mount options, or swap settings.

{
  encryptedName ? "crypted",
  allowDiscards ? true,
  btrfsMountOptions ? [
    "compress=zstd:3"
    "noatime"
    "discard=async"
  ],
  swapRandomEncryption ? true,
  swapPriority ? 100,
  swapDiscardPolicy ? "both",
}:

{
  espContent = {
    type = "filesystem";
    format = "vfat";
    mountpoint = "/boot";
    mountOptions = [ "umask=0077" ];
  };

  luksContent = {
    type = "luks";
    name = encryptedName;

    settings = {
      inherit allowDiscards;
    };

    content = {
      type = "btrfs";
      extraArgs = [ "-f" ];

      subvolumes = {
        "@" = {
          mountpoint = "/";
          mountOptions = btrfsMountOptions;
        };

        "@home" = {
          mountpoint = "/home";
          mountOptions = btrfsMountOptions;
        };

        "@nix" = {
          mountpoint = "/nix";
          mountOptions = btrfsMountOptions;
        };

        "@log" = {
          mountpoint = "/var/log";
          mountOptions = btrfsMountOptions;
        };

        # Podman's rootful store, which would otherwise land on @. CoW comes off per inode with chattr +C; btrfs(5) has no per-subvolume nodatacow.
        "@containers" = {
          mountpoint = "/var/lib/containers/storage";
          mountOptions = [
            "noatime"
            "discard=async"
          ];
        };

        "@snapshots" = {
          mountpoint = "/.snapshots";
          mountOptions = btrfsMountOptions;
        };
      };
    };
  };

  # randomEncryption means the swap key dies on reboot, so hibernate-resume
  # across a reboot is off the table; use a keyed LUKS swap if that is ever wanted.
  swapContent = {
    type = "swap";
    randomEncryption = swapRandomEncryption;
    priority = swapPriority;
    discardPolicy = swapDiscardPolicy;
  };
}
