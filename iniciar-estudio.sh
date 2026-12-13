#!/usr/bin/env bash
# Abre o "estúdio" completo: Gil Studio Matting (fundo com IA) + OBS na placa NVIDIA,
# com o "modo gravação" (otimiza o sistema e desfaz tudo quando o OBS fecha).
#
# Opções:
#   --sem-ia          (ou GIL_STUDIO_SEM_IA=1)         abre só o OBS, sem o Matting
#   --sem-otimizar    (ou GIL_STUDIO_SEM_OTIMIZAR=1)   desliga o modo gravação
#   GIL_STUDIO_OBS_CMD="sleep 4"   (só para TESTE) substitui o comando do OBS,
#                                  assim dá para testar a restauração sem abrir o OBS.
# O modo gravação nunca pede senha e restaura tudo no fim, mesmo se o OBS fechar com erro.
AQUI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SEM_IA="${GIL_STUDIO_SEM_IA:-0}"
SEM_OTIMIZAR="${GIL_STUDIO_SEM_OTIMIZAR:-0}"
LOG=/tmp/gil-studio-otimizar.log
ARGS=()
for a in "$@"; do
  case "$a" in
    --sem-ia) SEM_IA=1 ;;
    --sem-otimizar) SEM_OTIMIZAR=1 ;;
    *) ARGS+=("$a") ;;
  esac
done
set -- "${ARGS[@]}"

log() { printf '%s\n' "$*" >>"$LOG" 2>/dev/null; echo "$*"; }
tem() { command -v "$1" >/dev/null 2>&1; }

# Estado anterior (vazio = não mexemos, então não restaura)
ANT_ENERGIA=""; ANT_NVIDIA=""; ANT_BALOES=""
RESTAURADO=0
OBS_PID=""

# fecha o processo e os filhos dele (o inhibit roda o OBS como filho)
matar_arvore() {
  local f
  for f in $(pgrep -P "$1" 2>/dev/null); do matar_arvore "$f"; done
  kill "$1" 2>/dev/null
}

restaurar() {
  [ "$RESTAURADO" = "1" ] && return
  RESTAURADO=1
  trap '' INT TERM
  if [ -n "$OBS_PID" ] && kill -0 "$OBS_PID" 2>/dev/null; then
    matar_arvore "$OBS_PID"
  fi
  [ "$SEM_OTIMIZAR" = "1" ] && return
  if [ -n "$ANT_ENERGIA" ]; then
    powerprofilesctl set "$ANT_ENERGIA" >/dev/null 2>&1 && log "[restaurado] energia: $ANT_ENERGIA" || log "[aviso] não consegui restaurar a energia"
  fi
  if [ -n "$ANT_NVIDIA" ]; then
    nvidia-settings -a "[gpu:0]/GpuPowerMizerMode=$ANT_NVIDIA" >/dev/null 2>&1 && log "[restaurado] placa NVIDIA: modo $ANT_NVIDIA" || log "[aviso] não consegui restaurar a placa NVIDIA"
  fi
  if [ -n "$ANT_BALOES" ]; then
    gsettings set org.gnome.desktop.notifications show-banners "$ANT_BALOES" >/dev/null 2>&1 && log "[restaurado] notificações: $ANT_BALOES" || log "[aviso] não consegui restaurar as notificações"
  fi
  log "Modo gravação desligado"
}

if [ "$SEM_OTIMIZAR" != "1" ]; then
  : >"$LOG" 2>/dev/null
  # Aviso visível ANTES de desligar os balões
  tem notify-send && notify-send "Gil Studio: modo gravação ligado" >/dev/null 2>&1
  trap restaurar EXIT
  trap 'restaurar; exit 143' TERM
  trap 'restaurar; exit 130' INT
  trap 'restaurar; exit 129' HUP
  log "[modo gravação] ligado"
  # a) perfil de energia
  if tem powerprofilesctl; then
    v="$(powerprofilesctl get 2>/dev/null)"
    if [ -n "$v" ] && powerprofilesctl set performance >/dev/null 2>&1; then
      ANT_ENERGIA="$v"; log "[modo gravação] energia: performance (antes: $v)"
    else log "[aviso] energia: não consegui mudar"; fi
  fi
  # b) NVIDIA em desempenho máximo
  if tem nvidia-settings; then
    v="$(nvidia-settings -q "[gpu:0]/GpuPowerMizerMode" -t 2>/dev/null | head -n1 | tr -d '[:space:]')"
    case "$v" in
      [0-9]*)
        # o nvidia-settings devolve sucesso mesmo quando falha: confere lendo de volta
        nvidia-settings -a "[gpu:0]/GpuPowerMizerMode=1" >/dev/null 2>&1
        novo="$(nvidia-settings -q "[gpu:0]/GpuPowerMizerMode" -t 2>/dev/null | head -n1 | tr -d '[:space:]')"
        if [ "$novo" = "1" ]; then
          ANT_NVIDIA="$v"; log "[modo gravação] placa NVIDIA: desempenho máximo (antes: $v)"
        else log "[aviso] placa NVIDIA: não consegui mudar (segue como está)"; fi ;;
      *) log "[aviso] placa NVIDIA: não consegui ler o modo" ;;
    esac
  fi
  # c) notificações sem balão (GNOME)
  if tem gsettings; then
    v="$(gsettings get org.gnome.desktop.notifications show-banners 2>/dev/null)"
    if [ -n "$v" ] && gsettings set org.gnome.desktop.notifications show-banners false >/dev/null 2>&1; then
      ANT_BALOES="$v"; log "[modo gravação] notificações: sem balão (antes: $v)"
    else log "[aviso] notificações: não consegui mudar"; fi
  fi
  # e) webcams: sem queda automática de fps em pouca luz (não precisa restaurar)
  if tem v4l2-ctl; then
    for cam in /dev/v4l/by-id/*-video-index0; do
      [ -e "$cam" ] || continue
      v4l2-ctl -d "$cam" -c exposure_dynamic_framerate=0 >/dev/null 2>&1 && log "[modo gravação] webcam: fps fixo ($(basename "$cam" | cut -c1-40))"
    done
  fi
fi

if [ "$SEM_IA" != "1" ] && [ -x "$AQUI/matting/.venv/bin/python" ] && ! pgrep -f gil_studio_matting.py >/dev/null; then
  "$AQUI/matting/.venv/bin/python" "$AQUI/matting/gil_studio_matting.py" >/tmp/gil-studio-matting.log 2>&1 &
  sleep 4   # dá tempo da câmera virtual começar antes do OBS abrir
fi
if tem nvidia-smi; then
  export __NV_PRIME_RENDER_OFFLOAD=1 __GLX_VENDOR_LIBRARY_NAME=nvidia
fi

# Comando do OBS
if [ -n "$GIL_STUDIO_OBS_CMD" ]; then
  # shellcheck disable=SC2206
  CMD=($GIL_STUDIO_OBS_CMD "$@")
elif tem obs; then CMD=(obs "$@")
else CMD=(flatpak run com.obsproject.Studio "$@"); fi

# d) sem descanso de tela/suspensão enquanto o OBS estiver aberto
if [ "$SEM_OTIMIZAR" != "1" ]; then
  if tem gnome-session-inhibit; then
    CMD=(gnome-session-inhibit --inhibit idle:suspend --reason "Gil Studio gravando" "${CMD[@]}")
    log "[modo gravação] sem descanso de tela e suspensão"
  elif tem systemd-inhibit; then
    CMD=(systemd-inhibit --what=idle:sleep --why="Gil Studio gravando" "${CMD[@]}")
    log "[modo gravação] sem descanso de tela e suspensão"
  fi
fi

"${CMD[@]}" &
OBS_PID=$!
wait "$OBS_PID"
CODIGO=$?
OBS_PID=""
exit "$CODIGO"
