{ lib, ... }:

# Qwen4-35B-A3B on nomad's integrated Arc B390: an OpenAI endpoint on 127.0.0.1:8732/v1, rootless
# podman, started by llm-start -- nomad's counterpart of liltig's halogen. On demand, nothing
# resident until asked.
#
# Why Vulkan and not SYCL. Measured on this exact chip (Core Ultra X7 358H + Arc B390), llama.cpp's
# Vulkan backend beat its SYCL one: 633 vs 615 pp512 and 33.0 vs 30.9 tg128 with Level Zero enabled
# on the SYCL side. Vulkan also needs nothing installed: Mesa 26.3.1's ANV driver is already the
# display driver (`vulkaninfo` names the card "Intel(R) Arc(tm) B390 (PTL)"), where the SYCL route
# wants oneAPI's runtime plus the Level Zero loader and Intel's compute runtime in the container.
#
# Why this image tag and not nixpkgs' llama-cpp. Qwen4 support landed upstream 2026-12-03
# (ggml-org/llama.cpp#33626). nixpkgs pins llama-cpp 1.0.0, which is 610 commits *behind* that
# merge, so the package cannot even read the file. v1.1.1 contains it (compare v1.1.1...74e7f44 =
# behind, i.e. the merge is an ancestor) and the Vulkan server image for it is published, so the
# engine is pinned by image tag instead of by flake.lock.
#
# Qwen4 specifics, all three of them.
#   * The model is 35B body + 20.5B per-layer n-gram embedding (PLE) + 2B MTP. Unsloth's UD quants
#     put the whole PLE table alone in shard 2 (`per_layer_token_embd`, 10.73 GiB as IQ4_NL), and
#     `-ot per_layer_token_embd=CPU` keeps that table in system RAM while the body goes to the GPU.
#     Without the override the table is just another 10.7 GiB of VRAM.
#   * The two ops the arch is made of -- Gated DeltaNet and the sparse-attention indexer -- have
#     Vulkan kernels on master (GGML_OP_GATED_DELTA_NET, GGML_OP_LIGHTNING_INDEXER in
#     ggml-vulkan.cpp); OpenVINO's backend had neither, which is what killed the ovgenai route.
#   * Sampling follows the model card's thinking-mode set (temp 1.0 / top-p 0.95 / top-k 20 /
#     min-p 0). llama.cpp is a text engine, so it needs --jinja to render the chat template itself;
#     without it the thinking markers and tool calls come out wrong.
#
# Sizing. The B390 is UMA: `vulkaninfo` reports a 46.71 GiB device-local heap carved from the same
# 62 GiB of LPDDR5 the CPU uses, so model + KV + desktop all draw from one pool. The 23.02 GiB body
# sits in that heap with room to spare and the table stays in RAM. Only 10 of the 40 layers keep a
# growing cache (Gated DeltaNet on the other 30 holds a fixed state), which is what makes the
# context cheap: the 16k that this unit shipped with measured under 0.4 GiB of f16 KV, i.e. about
# 26 KB/token, so 256k is ~6.4 GiB f16 and half that on the q8_0 cache below (arithmetic from that
# 16k number, not a measurement -- llama.cpp only prints its own KV figure at `-lv 4`). With the
# model resident, `free` showed 17 GiB of the 62 GiB still available, and llama.cpp refuses to
# start rather than silently spill, so a wrong guess is loud.
#
# Why 256k and not 16k: pi. pi measured its own opening prompt at 16,963 tokens (its system prompt,
# the default tool set and the pi-lens/MCP tool schemas) and llama.cpp answered `400 exceed_context_
# size_error, n_prompt_tokens 16963, n_ctx 16384` -- so at 16k the model could not serve a single pi
# turn, not even an empty one. 256k leaves ~239k of conversation after that overhead and still sits
# well inside n_ctx_train (1,048,576). Whatever is set here has to be copied to `contextWindow` in
# pi/models.json, or pi sizes its compaction against a window the server does not have.
#
# MTP. On. Every Qwen4 quant carries the 2B multi-token-prediction block in-file, and the binary in
# this image lists `draft-mtp` among --spec-type values, so no separate draft model is needed. It is
# the single best lever on this box: decode here is memory-bandwidth bound, and one accepted draft
# chain serves several tokens per weight read. Depth is the knob worth measuring -- llama.cpp
# defaults to --spec-draft-n-max 3, while the 2026-11 measurements on this same laptop with strata
# found the deepest drafting arm the one the data supported (mtp-max-t=8 at 45.8-46.8 tok/s), so
# after deploy the choice is re-checked at 3 and 8 rather than assumed.
#
# Rootless podman. No --group-add for --device=/dev/dri: renderD128 is 0666 on this box. The user
# needs no linger because the unit lives in the system manager and starts on demand (llm-start);
# note that `podman exec` then needs sudo, as with the old strata unit.

let
  user = "cvandesande";
  home = "/home/${user}";
  modelsDir = "${home}/models/qwen4";

  image = "ghcr.io/ggml-org/llama.cpp:server-vulkan-v1.1.1";

  model = "Qwen4-35B-A3B-UD-Q4_K_XL-00001-of-00002.gguf"; # 23.02 GiB, the body
  mmproj = "mmproj-F16.gguf"; # 0.86 GiB, the vision encoder

  # Must match `contextWindow` for qwen4 in pi/models.json. See the sizing note above for why 256k.
  ctx = 262144;
in
{
  # Rootless containers in a system unit need the user's /run/user/1000 to exist, so
  # oci-containers reads users.users.<user>.linger to order the unit (oci-containers.nix:441) and
  # fails to evaluate while it is null. The strata removal dropped the only setting of it, so it
  # comes back here: this module is the reason linger is needed again.
  users.users.${user}.linger = true;

  systemd.tmpfiles.rules = [
    "d ${modelsDir} 0755 ${user} users -"
  ];

  virtualisation.oci-containers = {
    backend = "podman";
    containers.qwen4 = {
      inherit image;
      pull = "always"; # fresh digest of a pinned tag; on-demand start, so no boot-time stall
      autoStart = false;
      podman.user = user;
      ports = [ "127.0.0.1:8732:8080" ]; # loopback: no key on this port, same deal as halogen
      volumes = [ "${modelsDir}:/models:ro" ];
      entrypoint = "/app/llama-server"; # pinned: the image entrypoint today, verified with podman
      # cmd is a listOf str and each element is escaped as one argv word, so a flag and its value
      # are separate items here -- one string per flag would hand llama-server "-m /models/x".
      cmd = [
        "-m" "/models/${model}"
        "--mmproj" "/models/${mmproj}"
        "--alias" "qwen4-35b-a3b" # the name /v1/models and pi's provider entry use
        "-ngl" "99" # all layers to the GPU; the PLE override below is what keeps that honest
        "--override-tensor" "per_layer_token_embd=CPU"
        "--jinja"
        "--spec-type" "draft-mtp" # in-checkpoint MTP; verified against --help in this image
        "--spec-draft-n-max" "3" # llama.cpp default; measured against 8 after deploy
        "-c" (toString ctx)
        "-fa" "on"
        "--cache-type-k" "q8_0"
        "--cache-type-v" "q8_0"
        "--host" "0.0.0.0" # binds every interface in the container; the published port above is
        # what keeps it loopback-only, so this flag is not the boundary and must not become one
        "--port" "8080"
        "--temp" "1.0"
        "--top-p" "0.95"
        "--top-k" "20"
        "--min-p" "0.0"
      ];
      extraOptions = [
        "--device=/dev/dri"
        "--shm-size=2g"
      ];
    };
  };

  # A pull at start is on the critical path of llm-start, and oci-containers gives the unit no start
  # timeout at all ([Service] TimeoutStartSec=0) -- an unreachable registry then holds the unit open
  # indefinitely. It goes in serviceConfig, not unitConfig: TimeoutStartSec is a [Service] key, and
  # in [Unit] systemd drops it with "Unknown key 'TimeoutStartSec' in section [Unit], ignoring." and
  # the 0 below stays in force. serviceConfig merges over the module's own value, and mkForce is what
  # wins: both definitions sit at the same priority, and two of them is an eval error, not an override.
  systemd.services.podman-qwen4.serviceConfig.TimeoutStartSec = lib.mkForce "900";

  environment.shellAliases = {
    llm-start = "sudo systemctl start podman-qwen4";
    llm-stop = "sudo systemctl stop podman-qwen4";
    llm-status = "systemctl is-active podman-qwen4";
    llm-logs = "journalctl -u podman-qwen4 -f";
    llm-update = "podman pull ${image}";
    # the model is 34 GiB of weights: check it is on disk before waiting for a load to fail
    llm-models = "ls -l ${modelsDir}";
  };
}
