{ pkgs, lib, ... }:

{
  users.users.cvandesande = {
    extraGroups = [
      "libvirtd"
    ];

    # Pinned so a lost /var/lib/nixos/auto-subuid-map cannot move the range out from under the rootless store's files; check /etc/subuid before reusing.
    subUidRanges = [
      {
        startUid = 100000;
        count = 65536;
      }
    ];
    subGidRanges = [
      {
        startGid = 100000;
        count = 65536;
      }
    ];
  };

  boot.binfmt.emulatedSystems = [ "aarch64-linux" ];
  boot.binfmt.preferStaticEmulators = true;

  # chattr/lsattr: +C is the only way to set and read NOCOW on a shared btrfs (btrfs(5)).
  environment.systemPackages = [
    pkgs.e2fsprogs

    # Build clients that must exist on their own BEFORE pkgs.docker is removed.
    # `docker buildx` is not a standalone install today: the docker CLI wrapper
    # injects DOCKER_CLI_PLUGIN_DIRS pointing at pkgs.docker-buildx, so removing
    # docker silently removes the buildx (and compose) client with it.
    # pkgs.buildkit supplies buildctl for the standalone daemon's cache/GC
    # inspection. Digest reads use crane, already in profiles/dev-toolchain.nix.
    # Context: dockers/talos/tirnanog/rockpi/PODMAN.md (podman port).
    # skopeo deliberately not added: the port reads digests with crane.
    pkgs.buildkit
    pkgs.docker-buildx
  ];

  # +C: no CoW, to avoid btrfs fragmentation. Mount options cannot do this per subvolume (btrfs(5)), and it covers only inodes created after it.
  systemd.tmpfiles.rules = [
    "d /var/lib/containers/storage - - - - -"
    "h /var/lib/containers/storage - - - - +C"

    # Every level named: tmpfiles makes unmentioned intermediates root-owned and then refuses the transition, stranding rootless podman.
    "d /home/cvandesande/.local/share/containers 0700 cvandesande users -"
    "d /home/cvandesande/.local/share/containers/storage 0700 cvandesande users -"
    "h /home/cvandesande/.local/share/containers/storage - - - - +C"

    "d /var/lib/libvirt/images 0711 root root -"
    "h /var/lib/libvirt/images - - - - +C"
  ];

  virtualisation = {
    podman = {
      enable = true;
      dockerCompat = true;
    };

    libvirtd = {
      enable = true;
      extraOptions = [
        "--timeout"
        "0"
      ];
      qemu = {
        package = pkgs.qemu_kvm;
        runAsRoot = true;
        swtpm.enable = true;
      };
    };

    spiceUSBRedirection.enable = true;
  };

  systemd.services.libvirtd.wantedBy = lib.mkForce [ ];
}
