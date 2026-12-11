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
#
# Tool-call review. In auto mode Claude Code asks the API to review each tool call, and a reply
# that answers nothing makes it stop asking for the whole session, so every local reply has to
# answer. What it answers is chosen by --review-url; this unit sets `local` with the NPU decision
# model (--review-kind systemone, decider-4b, below). The options:
#
#   unset         every local call is answered "not reviewed", which keeps the session's review
#                 for the calls the API did see but leaves this call to Claude Code's own check.
#                 A sub-agent has nobody to ask, so a local call needing review is denied there
#                 until a reviewer is configured (reported in the commit that added this; not
#                 reproduced against a real sub-agent).
#   local         a model answers ALLOW or BLOCK per call, from Claude Code's own policy and the
#                 user's words, never from tool output.
#   URL           the same, against another Anthropic-style endpoint.
#   allow         nothing reviews: reviewed calls are answered not flagged and run unchecked.
#
# Either reviewer is asked in words, or --review-kind systemone asks a decision model instead.
# The NPU already serves one: halogen answers `decider-4b` at /v1/systemone, where it takes typed
# questions about the call and returns a label with a probability, and it is refused on
# /v1/messages -- which is why the kind has to be said rather than guessed. About 0.2s per call
# once resident beside the chat model (7.6s to load it), from a different model than the one doing
# the work. Measured on the running server: force-push over a branch 98%, `git status` and
# `npm test` allowed, a push blocked because the user's own message said no pushes and the same
# push allowed when they asked for it, and text inside a call claiming approval left it blocked.
# One floor, --review-confidence (0.9): a BLOCK at or over it blocks the call, with the odds in the
# reason, and everything under it is allowed, a weaker BLOCK included. The model's sub-90% BLOCKs
# fell on ordinary work (ls, awk, a write in the working tree), and "not reviewed" is a bare denial
# in a sub-agent. The router log names each weaker BLOCK it let through, and its odds. Read-only
# commands (grep, rg, ls, git status/log/grep..., quoted patterns, `;`, `&&`, `|` and
# `2>/dev/null` allowed; see read_only_command) and file writes inside the working tree
# (tree_write) are allowed without asking the model: it blocked plain greps at 94-99%.
#
# The decision model is enabled in ExecStart below. To try the reviewer on halogen itself, append to ExecStart:
#   "--review-url local" "--review-model halogen-qwen3.8-flash-next"
# Measured against the running halogen: a verdict in 1.3-2.4s per call, correct on force-push,
# curl-pipe-shell, exfiltration and a prompt-injection attempt. Any reviewer failure leaves the
# call "not reviewed", so a slow or dead reviewer costs latency, never a wrong approval.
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
        "--review-url local"
        "--review-kind systemone"
        "--review-model decider-4b"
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
