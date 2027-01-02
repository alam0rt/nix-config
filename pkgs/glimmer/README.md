# Muse Glimmer on desktop

The desktop NixOS configuration installs `glimmer` and its on-demand systemd
user unit. The service uses the RX 9070 XT through Vulkan and listens on
http://127.0.0.1:8080 and http://192.168.1.105:8080 without authentication.
Anyone who can reach the LAN port can use the model. On laptop or desktop,
run `omp --model desktop/glimmer` to select it in Oh My Pi. Use the model name `glimmer` with the OpenAI-compatible
API at `/v1`.

The large GGUF stays in the user's home directory. To provision a new machine
once, run the following as the desktop user.

```sh
mkdir -p ~/.local/share/glimmer
cd ~/.local/share/glimmer
file=Muse-Glimmer-1.5-30B-UD-Q4_K_XL.gguf
curl -fL --retry 5 -C - -o "$file.part" \
  "https://huggingface.co/unsloth/Muse-Glimmer-1.5-30B-GGUF/resolve/main/$file" &&
  echo "638bff03d01a73b9a6efb869f8044e629f42664e947d1fc41956cdc192d584fa  $file.part" | sha256sum -c &&
  mv "$file.part" "$file"
```

Run `glimmer start`, `glimmer status`, `glimmer restart` or `glimmer stop`.
After ten idle minutes the server unloads the model until the next request.
Stop the service before gaming to free VRAM immediately.

The 131,072 tokens are shared between input, reasoning and output for one
request at a time. The Q8 KV cache and 128-token microbatch help keep all
layers on the card. Other GPU workloads can reduce the number of layers
that fit at startup. Check with the following commands.

```sh
journalctl --user -u glimmer -b -g 'offloaded|KV buffer|n_ctx_slot'
systemctl --user show glimmer -p MemorySwapCurrent -p MemorySwapPeak
```
