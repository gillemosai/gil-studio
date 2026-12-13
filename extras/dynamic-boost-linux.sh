#!/usr/bin/env bash
# Gil Studio: liga o Dynamic Boost da NVIDIA em notebooks (Linux).
# O Dynamic Boost deixa a placa de vídeo usar mais energia quando precisa
# (ex.: RTX 3060 Laptop de 115 W para até 130 W). Ajuda em IA e jogos.
#
# Uso (pede a sua senha):
#   sudo bash dynamic-boost-linux.sh ligar      liga e confere; se não funcionar, desfaz sozinho
#   sudo bash dynamic-boost-linux.sh desligar   desliga e remove o que este script criou
#   bash dynamic-boost-linux.sh status          mostra se está ligado e os limites de energia
set -u

SERVICO_DOC="$(ls /usr/share/doc/nvidia-kernel-common-*/nvidia-powerd.service 2>/dev/null | sort -V | tail -1)"
SERVICO="/etc/systemd/system/nvidia-powerd.service"
DBUS_CONF="/etc/dbus-1/system.d/nvidia-dbus.conf"
MARCA="# criado pelo Gil Studio"

status() {
  echo "Serviço nvidia-powerd: $(systemctl is-active nvidia-powerd 2>/dev/null)"
  nvidia-smi --query-gpu=name,power.draw,enforced.power.limit,power.default_limit,power.max_limit \
    --format=csv 2>/dev/null || echo "nvidia-smi não encontrado"
}

precisa_root() {
  if [ "$(id -u)" != "0" ]; then echo "Rode com sudo: sudo bash $0 $1"; exit 1; fi
}

desligar() {
  systemctl disable --now nvidia-powerd >/dev/null 2>&1
  grep -q "$MARCA" "$SERVICO" 2>/dev/null && rm -f "$SERVICO"
  grep -q "Gil Studio" "$DBUS_CONF" 2>/dev/null && rm -f "$DBUS_CONF"
  systemctl daemon-reload
  systemctl reload dbus >/dev/null 2>&1
  echo "Dynamic Boost desligado e arquivos removidos."
}

ligar() {
  [ -x /usr/bin/nvidia-powerd ] || { echo "Este driver da NVIDIA não tem o nvidia-powerd."; exit 1; }
  if [ ! -f "$SERVICO" ]; then
    [ -n "$SERVICO_DOC" ] || { echo "Não achei o arquivo do serviço que vem com o driver."; exit 1; }
    { echo "$MARCA"; cat "$SERVICO_DOC"; } > "$SERVICO"
  fi
  if [ ! -f "$DBUS_CONF" ]; then
    cat > "$DBUS_CONF" <<'EOF'
<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-BUS Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<!-- Gil Studio: permite ao nvidia-powerd (Dynamic Boost) registrar o seu nome no D-Bus -->
<busconfig>
  <policy user="root">
    <allow own="nvidia.powerd.server"/>
  </policy>
  <policy context="default">
    <allow send_destination="nvidia.powerd.server"/>
    <allow receive_sender="nvidia.powerd.server"/>
  </policy>
</busconfig>
EOF
  fi
  systemctl daemon-reload
  systemctl reload dbus >/dev/null 2>&1
  systemctl enable --now nvidia-powerd >/dev/null 2>&1
  sleep 6
  if [ "$(systemctl is-active nvidia-powerd)" = "active" ]; then
    echo "Dynamic Boost LIGADO. Ele continua ligado depois de reiniciar o PC."
    status
  else
    echo "O nvidia-powerd não ficou rodando. Este notebook provavelmente não libera o Dynamic Boost no Linux."
    echo "Últimas mensagens do serviço:"
    journalctl -u nvidia-powerd -n 15 --no-pager 2>/dev/null
    desligar
  fi
}

case "${1:-status}" in
  ligar) precisa_root ligar; ligar ;;
  desligar) precisa_root desligar; desligar ;;
  status) status ;;
  *) echo "Use: ligar, desligar ou status"; exit 1 ;;
esac
