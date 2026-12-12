# Dual-boot profile for nomad, on top of secure-boot-luks.nix. The pinned
# lanzaboote turns boot.lanzaboote.settings into loader.conf (key=value) only,
# so the Windows chainload entry has to ship as a loader drop-in; tmpfiles
# rewrites it after the lanzaboote installer on every boot, whatever the
# installer did to loader/entries. systemd-boot (and thus lanzaboote) only
# auto-discovers .efi files on its own ESP, hence the explicit `volume` for
# the firmware's first ESP.

{ lib, pkgs, ... }:

let
  # PARTUUID of the Windows ESP (partition 1); read it with blkid after the
  # install -- the placeholder boots nothing.
  windowsEspGuid = "00000000-0000-0000-0000-000000000000";

  # loader entry id = file name without .conf, which is what loader.conf's
  # `default` matches against below.
  windowsEntry = pkgs.writeText "windows-loader-entry.conf" ''
    title Windows Boot Manager
    linux /EFI/Microsoft/Boot/bootmgfw.efi
    volume ${windowsEspGuid}
  '';
in
{
  boot = {
    # timeout 0 in secure-boot-luks.nix hides the menu; dual boot needs it
    # visible, but short -- Windows is the default entry, so any unattended
    # boot lands in Windows after the timeout. secure-boot-luks sets the
    # plain value, so overriding it takes mkForce.
    loader.timeout = lib.mkForce 5;

    # loader.conf lines, which the keyValue settings format does support;
    # overrides the "nixos-*" default.
    lanzaboote.settings.default = "windows";
  };

  # systemd-tmpfiles-setup runs after systemd-install-bootloader, so this
  # lands after the lanzaboote installer has written its own entries.
  systemd.tmpfiles.rules = [
    "f /boot/loader/entries/windows.conf 0444 - - - ${windowsEntry}"
  ];
}
