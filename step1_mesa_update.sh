#!/bin/bash
# ═══════════════════════════════════════════════════════════════
#  step1_mesa_update.sh — Solo actualizar Mesa (paso 1)
#  Uso: sudo ./step1_mesa_update.sh
#  Usa ppa:oibaf/graphics-drivers (el único PPA de Mesa disponible)
# ═══════════════════════════════════════════════════════════════

if [[ $EUID -ne 0 ]]; then
    echo "❌ Ejecuta con sudo: sudo ./step1_mesa_update.sh"
    exit 1
fi

PPA="oibaf"

echo "════════════════════════════════════════"
echo "  PASO 1: Actualizar Mesa (ppa:oibaf/graphics-drivers)"
echo "════════════════════════════════════════"

# Estado inicial — para comparar después
echo ""
echo "[ Estado ANTES ]"
vulkaninfo 2>/dev/null | grep -E "driverVersion|driverInfo|deviceName" | head -5
dpkg -l mesa-vulkan-drivers 2>/dev/null | grep "^ii" | awk '{print "Mesa actual:", $3}'

echo ""
echo "[ Añadiendo PPA... ]"
echo "→ oibaf/graphics-drivers (bleeding-edge, fixes para Arc ARL)"
add-apt-repository -y ppa:oibaf/graphics-drivers

echo ""
echo "[ Actualizando lista de paquetes... ]"
apt-get update -qq

echo ""
echo "[ Instalando Mesa actualizado... ]"
MESA_PKGS="mesa-vulkan-drivers libgl1-mesa-dri mesa-libgallium libegl-mesa0 libglx-mesa0 libgl1-mesa-dri:i386 libegl-mesa0:i386 libglx-mesa0:i386 mesa-libgallium:i386"
apt-get install -y --only-upgrade $MESA_PKGS 2>&1 | grep -E "upgraded|Inst|already" | head -15

echo ""
echo "[ Estado DESPUÉS ]"
MESA_NEW=$(dpkg -l mesa-vulkan-drivers 2>/dev/null | grep "^ii" | awk '{print $3}' | head -1)
echo "Mesa instalado: $MESA_NEW"
echo ""
echo "✅ Mesa actualizado."
echo ""
echo "⚠ PRÓXIMO PASO: reinicia y mide tok/s en LM Studio"
echo "   sudo reboot"
echo ""
echo "Tras reiniciar, verifica con:"
echo "   vulkaninfo 2>/dev/null | grep driverName"
echo "   vulkaninfo 2>/dev/null | grep driverInfo"
