{ ... }:

{
  # Keep the journal across reboots so the user manager's own logs survive
  # a slow shutdown and can be inspected afterwards.
  services.journald.settings.Journal.Storage = "persistent";

  # Cap how long a stuck user manager can delay shutdown (default 120s).
  systemd.services."user@".serviceConfig.TimeoutStopSec = "20s";
}
