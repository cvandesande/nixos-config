{ pkgs, ... }:

# halogen-qwen* goes to halogen on :8731, the rest to api.anthropic.com. Source: ./claude-router.
#
# One prefix, and it is halogen's own: /health and /v1/models both name the loaded checkpoint
# `halogen-qwen3.8-flash-next`, and any other name is answered with that model plus a `is not a
# model here` line in its log (checked against the running server). So clients name it exactly,
# and nothing else is routed here.
#
# Chosen over also keeping the old `qwen` prefix, which the local-worker agent used until now
# (42,755 requests in 14 days, that name and no other). There is no "unknown local model" branch
# in pick(): a name matching no prefix goes to --default, so a request still carrying the old
# `qwen3.8-flash-next-coding` alias -- Claude Code pins it in ~/.claude.json clientDataCacheSlots,
# whether a resume replays it is unchecked -- is sent to api.anthropic.com, which rejects it as an
# invalid model. Loud failure, after the prompt left the box; accepted to keep one prefix.
{
  environment.sessionVariables.ANTHROPIC_BASE_URL = "http://127.0.0.1:8090";

  systemd.services.claude-router = {
    description = "Claude Code model router (halogen-qwen* -> local halogen, else Anthropic)";
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    serviceConfig = {
      ExecStart = builtins.concatStringsSep " " [
        "${pkgs.python3}/bin/python3"
        "${./claude-router/router.py}"
        "--listen 127.0.0.1:8090"
        "--local http://127.0.0.1:8731"
        "--default https://api.anthropic.com"
        "--local-prefix halogen-qwen"
      ];
      Restart = "on-failure";
      RestartSec = 2;

      DynamicUser = true;
      NoNewPrivileges = true;
      PrivateTmp = true;
      PrivateDevices = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      ProtectControlGroups = true;
      RestrictAddressFamilies = [
        "AF_INET"
        "AF_INET6"
      ];
      RestrictNamespaces = true;
      LockPersonality = true;
      MemoryDenyWriteExecute = true;
      SystemCallArchitectures = "native";
    };
  };
}
