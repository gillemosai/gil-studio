#!/usr/bin/env bash
# Abre o "estúdio" completo: Gil Studio Matting (fundo com IA) + OBS na placa NVIDIA.
AQUI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# --sem-ia (ou GIL_STUDIO_SEM_IA=1): abre só o OBS, sem o Gil Studio Matting.
SEM_IA="${GIL_STUDIO_SEM_IA:-0}"
ARGS=()
for a in "$@"; do
  if [ "$a" = "--sem-ia" ]; then SEM_IA=1; else ARGS+=("$a"); fi
done
set -- "${ARGS[@]}"
if [ "$SEM_IA" != "1" ] && [ -x "$AQUI/matting/.venv/bin/python" ] && ! pgrep -f gil_studio_matting.py >/dev/null; then
  "$AQUI/matting/.venv/bin/python" "$AQUI/matting/gil_studio_matting.py" >/tmp/gil-studio-matting.log 2>&1 &
  sleep 4   # dá tempo da câmera virtual começar antes do OBS abrir
fi
if command -v nvidia-smi >/dev/null 2>&1; then
  export __NV_PRIME_RENDER_OFFLOAD=1 __GLX_VENDOR_LIBRARY_NAME=nvidia
fi
if command -v obs >/dev/null 2>&1; then exec obs "$@"; else exec flatpak run com.obsproject.Studio "$@"; fi
