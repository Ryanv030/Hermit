#!/bin/sh
# Download only when explicitly run. Verify the model before Hermit can discover it.
set -eu
name=Qwen3-0.6B-Q8_0.gguf
revision=23749fefcc72300e3a2ad315e1317431b06b590a
digest=9465e63a22add5354d9bb4b99e90117043c7124007664907259bd16d043bb031
folder="$HOME/Models/Qwen3-0.6B"
mkdir -p "$folder"
if [ -e "$folder/$name" ]; then
  echo "Checking the existing $name"
  printf '%s  %s\n' "$digest" "$folder/$name" | shasum -a 256 -c -
  exit 0
fi
tmp="$(mktemp "$folder/.download.XXXXXXXX")"
trap 'rm -f "$tmp"' EXIT
echo "Downloading $name (640 MB) from Qwen on Hugging Face"
curl -fL --proto '=https' --proto-redir '=https' --retry 2 \
  "https://huggingface.co/Qwen/Qwen3-0.6B-GGUF/resolve/$revision/$name" -o "$tmp"
printf '%s  %s\n' "$digest" "$tmp" | shasum -a 256 -c -
ln "$tmp" "$folder/$name"
echo "Ready. Open Hermit or choose Model > Rescan Models."
