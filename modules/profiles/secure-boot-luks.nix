{ lib, ... }:

{
  boot = {
    loader = {
      timeout = 0;
      systemd-boot = {
        enable = lib.mkForce false;
        configurationLimit = lib.mkDefault 7; # full UKIs on the ESP (espSize in storage.nix)
        editor = false;
      };

      efi.canTouchEfiVariables = true;
    };

    lanzaboote = {
      enable = true;
      pkiBundle = "/var/lib/sbctl";
    };

    initrd = {
      luks.devices.crypted.crypttabExtraOpts = [
        "tpm2-device=auto"
        "fido2-device=auto"
      ];
    };

    plymouth.enable = true;

    consoleLogLevel = 3;
    kernelParams = [
      "quiet"
      "udev.log_level=3"
      "systemd.show_status=auto"
    ];
  };

  # Workaround lives in storage/storage.nix: its unit name follows the
  # device path disko references swap by, which depends on the layout mode.
}
