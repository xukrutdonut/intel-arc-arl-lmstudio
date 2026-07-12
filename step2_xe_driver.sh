#!/bin/bash
# ═══════════════════════════════════════════════════════════════
#  step2_xe_driver.sh — Forzar driver xe para Arc ARL (paso 2)
#  Solo ejecutar si paso 1 (Mesa) no fue suficiente
#  Uso: sudo ./step2_xe_driver.sh
# ═══════════════════════════════════════════════════════════════

if [[ $EUID -ne 0 ]]; then
    echo "❌ Ejecuta con sudo: sudo ./step2_xe_driver.sh"
    exit 1
fi

GRUB_FILE="/etc/default/grub"
DEVICE_ID="7d51"

echo "════════════════════════════════════════"
echo "  PASO 2: Forzar driver xe para Arc ARL"
echo "  Device ID: 0x$DEVICE_ID"
echo "════════════════════════════════════════"

# Verificar estado actual
echo ""
echo "[ Estado actual de drivers ]"
echo -n "  xe   usuarios: "; lsmod | grep "^xe " | awk '{print $3}' || echo "0"
echo -n "  i915 usuarios: "; lsmod | grep "^i915" | awk '{print $3}' || echo "0"
echo ""
echo "  GRUB actual:"
grep 'GRUB_CMDLINE_LINUX_DEFAULT' "$GRUB_FILE"

# Verificar si ya está aplicado
if grep -q "xe.force_probe" "$GRUB_FILE"; then
    echo ""
    echo "⚠ Los parámetros xe ya están en GRUB:"
    grep 'GRUB_CMDLINE_LINUX_DEFAULT' "$GRUB_FILE"
    echo ""
    echo "Si no está funcionando tras reiniciar, verifica con:"
    echo "  lsmod | grep xe"
    exit 0
fi

# Backup
BACKUP="${GRUB_FILE}.backup.$(date +%Y%m%d_%H%M%S)"
cp "$GRUB_FILE" "$BACKUP"
echo "  Backup: $BACKUP"

# Añadir parámetros
sed -i "s/GRUB_CMDLINE_LINUX_DEFAULT=\"\(.*\)\"/GRUB_CMDLINE_LINUX_DEFAULT=\"\1 i915.force_probe=!${DEVICE_ID} xe.force_probe=${DEVICE_ID}\"/" "$GRUB_FILE"

echo ""
echo "[ GRUB modificado ]"
grep 'GRUB_CMDLINE_LINUX_DEFAULT' "$GRUB_FILE"

echo ""
echo "[ Regenerando GRUB... ]"
update-grub 2>&1 | grep -v "^$" | tail -5

echo ""
echo "✅ Configuración xe aplicada."
echo ""
echo "⚠ PRÓXIMO PASO: reinicia y verifica"
echo "   sudo reboot"
echo ""
echo "Tras reiniciar, confirma que xe está activo:"
echo "   lsmod | grep xe     # debe tener >0 usuarios"
echo "   lsmod | grep i915   # debe tener 0 usuarios (o muy pocos)"
echo "   vulkaninfo 2>/dev/null | grep driverName"
