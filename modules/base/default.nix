{ ... }:

{
  imports = [
    ./kernel.nix
    ./nix-settings.nix
    ./shutdown.nix
    ./remote-access.nix
    ./users.nix
  ];
}
