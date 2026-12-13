#!/usr/bin/env bash
# ============================================================================
#  Gil Studio para OBS — instalador completo para Linux
#  Funciona com OBS nativo (apt/PPA) e OBS Flatpak.
#  - copia o projeto para ~/gil-studio
#  - instala e registra o script no OBS (sem precisar da janela de Scripts)
#  - deixa o cenário para ser montado sozinho na próxima vez que o OBS abrir
#  - opcional: instala o Gil Studio Matting (remoção de fundo com IA)
#  Uso:  bash instalar-linux.sh
# ============================================================================
set -e

ORIGEM="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJETO="$HOME/gil-studio"
FLATPAK_CFG="$HOME/.var/app/com.obsproject.Studio/config/obs-studio"
NATIVO_CFG="$HOME/.config/obs-studio"

echo ""
echo "Gil Studio para OBS - instalador Linux"
echo "---------------------------------------"

# 0) Projeto numa pasta fixa (a pasta Downloads costuma ser limpa)
if [ "$ORIGEM" != "$PROJETO" ]; then
  mkdir -p "$PROJETO"
  # copia tudo, preservando o ambiente do Matting (.venv e modelos) se já existir
  (cd "$ORIGEM" && tar --exclude='./matting/.venv' --exclude='./matting/modelos' -cf - .) | (cd "$PROJETO" && tar -xf -)
  echo "[ok] Projeto copiado para $PROJETO"
fi

# 1) Qual OBS está instalado?
if command -v obs >/dev/null 2>&1; then
  CFG="$NATIVO_CFG"; TIPO="nativo"
elif flatpak info com.obsproject.Studio >/dev/null 2>&1; then
  CFG="$FLATPAK_CFG"; TIPO="flatpak"
else
  echo "[erro] OBS não encontrado. Instale com:"
  echo "       sudo add-apt-repository ppa:obsproject/obs-studio && sudo apt update && sudo apt install obs-studio"
  exit 1
fi
if [ ! -d "$CFG/basic/scenes" ]; then
  echo "[erro] O OBS ainda não foi aberto nenhuma vez. Abra o OBS, feche e rode este instalador de novo."
  exit 1
fi
echo "[ok] OBS $TIPO encontrado"

# 2) OBS precisa estar fechado (ele regrava a configuração ao sair)
if pgrep -x obs >/dev/null 2>&1 || pgrep -f "com.obsproject.Studio" >/dev/null 2>&1; then
  echo "[erro] O OBS está aberto. Feche o OBS e rode de novo."
  exit 1
fi

# 3) Copia o script para dentro da pasta do OBS
DESTINO="$CFG/scripts/gil-studio"
mkdir -p "$DESTINO"
cp -r "$PROJETO/gil-studio.lua" "$PROJETO/assets" "$DESTINO/"
echo "[ok] Script instalado em $DESTINO"

# 4) Descobre a webcam: usa a Gil Studio Cam (Matting) se existir, senão a primeira câmera real
WEBCAM=""
for n in /sys/class/video4linux/video*; do
  [ -e "$n/name" ] || continue
  nome="$(cat "$n/name")"; dev="/dev/$(basename "$n")"
  case "$nome" in *"Gil Studio Cam"*) WEBCAM="$dev"; break;; esac
done
if [ -z "$WEBCAM" ]; then
  for n in $(ls -d /sys/class/video4linux/video* 2>/dev/null | sort -V); do
    nome="$(cat "$n/name" 2>/dev/null)"; dev="/dev/$(basename "$n")"
    idx="$(cat "$n/index" 2>/dev/null || echo 0)"
    case "$nome" in *[Ll]oopback*|*[Vv]irtual*|*"Gil Studio"*|*[Ss]tudio\ [Ff]low*|*[Dd]ummy*) continue;; esac
    [ "$idx" = "0" ] || continue          # cada webcam cria 2 dispositivos; o de vídeo é o index 0
    case "$nome" in *[Ii]ntegrat*|*[Bb]uilt-in*) [ -z "$EMBUTIDA" ] && EMBUTIDA="$dev"; continue;; esac
    WEBCAM="$dev"; break
  done
fi
[ -z "$WEBCAM" ] && WEBCAM="$EMBUTIDA"
echo "[ok] Webcam: ${WEBCAM:-nenhuma encontrada (escolha depois no OBS)}"

# 5) Registra o script e pede para montar o cenário ao abrir o OBS
python3 - "$CFG" "$DESTINO/gil-studio.lua" "$WEBCAM" <<'PY'
import json, sys, os, glob, shutil, time
cfg, script, webcam = sys.argv[1], sys.argv[2], sys.argv[3]
for f in [f for f in glob.glob(os.path.join(cfg, "basic", "scenes", "*.json"))]:
    try:
        data = json.load(open(f, encoding="utf-8"))
    except Exception as e:
        print(f"[aviso] Pulei {os.path.basename(f)}: {e}"); continue
    if not isinstance(data, dict) or "sources" not in data:
        continue
    lista = data.setdefault("modules", {}).setdefault("scripts-tool", [])
    item = next((s for s in lista if os.path.basename(s.get("path", "")) == "gil-studio.lua"), None)
    if item is None:
        item = {"path": script, "settings": {}}; lista.append(item)
    item["path"] = script
    st = item.setdefault("settings", {})
    ja_montado = any(s.get("name") == "Gil Studio" for s in data.get("sources", []))
    if not ja_montado:
        st["auto_build"] = True
    if webcam:
        st["webcam_device"] = webcam
        for s in data.get("sources", []):        # aponta a webcam já criada para o dispositivo certo
            if s.get("name") == "Gil Studio - Webcam" and s.get("id") == "v4l2_input":
                s.setdefault("settings", {})["device_id"] = webcam
    shutil.copy2(f, f + "." + time.strftime("%Y%m%d-%H%M%S") + ".bak")
    json.dump(data, open(f, "w", encoding="utf-8"), indent=4, ensure_ascii=False)
    print(f"[ok] Registrado na coleção: {os.path.basename(f)}" + ("" if ja_montado else " (cenário será montado ao abrir o OBS)"))
PY

# 6) Plugin de remoção de fundo para Flatpak (opcional, o Matting é melhor)
if [ "$TIPO" = "flatpak" ] && ! flatpak info com.obsproject.Studio.Plugin.BackgroundRemoval >/dev/null 2>&1; then
  ONDE="$(flatpak list --app --columns=application,installation 2>/dev/null | awk '$1=="com.obsproject.Studio"{print $2; exit}')"
  [ "$ONDE" = "user" ] && ESCOPO="--user" || ESCOPO="--system"
  read -r -p "Instalar o plugin simples de remoção de fundo do Flatpak? [s/N] " R
  if [[ "$R" =~ ^[sSyY] ]]; then flatpak install $ESCOPO -y flathub com.obsproject.Studio.Plugin.BackgroundRemoval || true; fi
fi

# 7) Gil Studio Matting (remoção de fundo com IA)
echo ""
if [ -x "$PROJETO/matting/.venv/bin/python" ]; then
  echo "[ok] Gil Studio Matting já instalado."
else
  echo "O Gil Studio Matting troca o fundo atrás de você com IA (qualidade profissional)."
  echo "Ele baixa cerca de 2,5 GB e leva uns 10 minutos."
  read -r -p "Instalar agora? [S/n] " R
  if [ -z "$R" ] || [[ "$R" =~ ^[sSyY] ]]; then
    bash "$PROJETO/matting/instalar-matting-linux.sh"
  else
    echo "Pode instalar depois com: bash $PROJETO/matting/instalar-matting-linux.sh"
  fi
fi

echo ""
echo "Pronto! Abra o OBS: a cena 'Gil Studio' será criada sozinha."
echo "Teclado numérico (Num Lock ligado): 1-9 layouts, 0 zoom no mouse, / formato da câmera."
echo ""
