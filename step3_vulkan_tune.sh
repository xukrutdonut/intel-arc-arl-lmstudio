#!/bin/bash
# ═══════════════════════════════════════════════════════════════
#  step3_vulkan_tune.sh — Optimización Vulkan + sistema para Arc ARL
#  Paso 3: CoopMat, mlock, governor, swappiness — TODO automático
#
#  Diagnóstico:
#    • .desktop: GGML_VK_DISABLE_COOPMAT=1  ← freno principal
#    • CPU governor: powersave
#    • mlock limit: 8192 KB (causa warning en log)
#    • swappiness: 60
#    • n-gpu-layers: 999999 ✅  flash-attn ✅  kv-offload ✅
#
#  Uso: sudo ./step3_vulkan_tune.sh
#  Para revertir: sudo ./step3_vulkan_tune.sh --revert
# ═══════════════════════════════════════════════════════════════

set -euo pipefail

REVERT=false
[[ "${1:-}" == "--revert" ]] && REVERT=true

if [[ $EUID -ne 0 ]]; then
    echo "❌ Ejecuta con sudo: sudo ./step3_vulkan_tune.sh"
    exit 1
fi

DESKTOP_FILE="/home/arkantu/.local/share/applications/lmstudio.desktop"
LIMITS_FILE="/etc/security/limits.conf"
SYSCTL_FILE="/etc/sysctl.d/99-llm-perf.conf"
APPIMAGE_PATH="/home/arkantu/lmstudio/LM-Studio-0.4.19-2-x64.AppImage"

echo "════════════════════════════════════════════════════════"
echo "  PASO 3: Optimización Vulkan + Sistema para Arc ARL"
echo "════════════════════════════════════════════════════════"

# ─────────────────────────────────────────────────────────────
# MODO REVERT
# ─────────────────────────────────────────────────────────────
if $REVERT; then
    echo ""
    echo "[ REVERTIENDO paso 3... ]"

    # Restaurar DISABLE_COOPMAT=1 en .desktop
    if [[ -f "${DESKTOP_FILE}.bak-step3" ]]; then
        cp "${DESKTOP_FILE}.bak-step3" "$DESKTOP_FILE"
        echo "  ✓ .desktop restaurado desde backup"
    else
        sed -i 's/GGML_VK_DISABLE_COOPMAT=0/GGML_VK_DISABLE_COOPMAT=1/' "$DESKTOP_FILE" 2>/dev/null || true
        echo "  ✓ .desktop: GGML_VK_DISABLE_COOPMAT=1 (revertido)"
    fi

    # Eliminar sysctl
    [[ -f "$SYSCTL_FILE" ]] && rm -f "$SYSCTL_FILE" && echo "  ✓ Eliminado $SYSCTL_FILE"
    sysctl --system > /dev/null 2>&1

    # Eliminar mlock lines
    sed -i '/# llm-perf-step3/d' "$LIMITS_FILE"
    sed -i '/arkantu.*memlock/d' "$LIMITS_FILE"
    sed -i '/arkantu.*nofile/d'  "$LIMITS_FILE"
    echo "  ✓ limits.conf restaurado"

    # Volver a powersave
    for cpu in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
        echo powersave > "$cpu" 2>/dev/null || true
    done
    systemctl disable cpu-performance-governor.service > /dev/null 2>&1 || true
    systemctl disable thp-madvise.service > /dev/null 2>&1 || true
    echo "  ✓ CPU governor → powersave"
    echo ""
    echo "✅ Revert completado. Reinicia LM Studio para aplicar."
    exit 0
fi

# ─────────────────────────────────────────────────────────────
# ESTADO PREVIO
# ─────────────────────────────────────────────────────────────
echo ""
echo "[ Estado ANTES ]"
echo "  CPU governor : $(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null || echo 'n/a')"
echo "  mlock limit  : $(su -s /bin/bash arkantu -c 'ulimit -l' 2>/dev/null) KB"
echo "  swappiness   : $(cat /proc/sys/vm/swappiness)"
echo "  COOPMAT en .desktop: $(grep -o 'GGML_VK_DISABLE_COOPMAT=[01]' "$DESKTOP_FILE" 2>/dev/null || echo 'no encontrado')"

# ─────────────────────────────────────────────────────────────
# 1. EDITAR .DESKTOP — quitar GGML_VK_DISABLE_COOPMAT=1
# ─────────────────────────────────────────────────────────────
echo ""
echo "[ 1/5 ] Habilitando Cooperative Matrix en lmstudio.desktop..."

# Backup
cp "$DESKTOP_FILE" "${DESKTOP_FILE}.bak-step3"
echo "  Backup: ${DESKTOP_FILE}.bak-step3"

# Cambiar 1 → 0
sed -i 's/GGML_VK_DISABLE_COOPMAT=1/GGML_VK_DISABLE_COOPMAT=0/' "$DESKTOP_FILE"
chown arkantu:arkantu "$DESKTOP_FILE"

# Verificar
NEW_VAL=$(grep -o 'GGML_VK_DISABLE_COOPMAT=[01]' "$DESKTOP_FILE")
echo "  ✅ .desktop actualizado: $NEW_VAL"
echo "  Nueva línea Exec:"
grep "^Exec=" "$DESKTOP_FILE"

# ─────────────────────────────────────────────────────────────
# 2. MLOCK — eliminar el warning del log
# ─────────────────────────────────────────────────────────────
echo ""
echo "[ 2/5 ] Configurando mlock ilimitado para arkantu..."

sed -i '/# llm-perf-step3/d' "$LIMITS_FILE"
sed -i '/arkantu.*memlock/d' "$LIMITS_FILE"
sed -i '/arkantu.*nofile/d'  "$LIMITS_FILE"

cat >> "$LIMITS_FILE" << 'EOF'
# llm-perf-step3
arkantu  soft  memlock  unlimited
arkantu  hard  memlock  unlimited
arkantu  soft  nofile   65536
arkantu  hard  nofile   65536
EOF

echo "  ✅ /etc/security/limits.conf: memlock=unlimited, nofile=65536"

# Aplicar en vivo al proceso llama-server activo (si existe)
LLAMA_PID=$(pgrep -f "llama-server" 2>/dev/null | head -1 || true)
if [[ -n "$LLAMA_PID" ]]; then
    prlimit --pid "$LLAMA_PID" --memlock=unlimited 2>/dev/null && \
        echo "  ✅ mlock ilimitado aplicado al proceso $LLAMA_PID en vivo" || \
        echo "  ⚠  No aplicado en vivo — se activará tras reiniciar LM Studio"
fi

# ─────────────────────────────────────────────────────────────
# 3. SYSCTL — swappiness, mmap, THP
# ─────────────────────────────────────────────────────────────
echo ""
echo "[ 3/5 ] Optimizando parámetros de memoria del kernel..."

cat > "$SYSCTL_FILE" << 'EOF'
# llm-perf-step3
vm.swappiness = 10
vm.dirty_ratio = 20
vm.dirty_background_ratio = 5
vm.max_map_count = 1048576
EOF

sysctl --system > /dev/null 2>&1
echo "  ✅ sysctl: swappiness=10, dirty_ratio=20, max_map_count=1048576"

# THP madvise (persistente)
echo madvise > /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null && \
    echo "  ✅ THP=madvise" || true

cat > /etc/systemd/system/thp-madvise.service << 'EOF'
[Unit]
Description=THP madvise para LLM
After=multi-user.target
[Service]
Type=oneshot
ExecStart=/bin/bash -c 'echo madvise > /sys/kernel/mm/transparent_hugepage/enabled'
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
EOF
systemctl enable thp-madvise.service > /dev/null 2>&1 && \
    echo "  ✅ thp-madvise.service habilitado (persistente)" || true

# ─────────────────────────────────────────────────────────────
# 4. CPU GOVERNOR → performance
# ─────────────────────────────────────────────────────────────
echo ""
echo "[ 4/5 ] CPU governor → performance..."

for cpu in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
    echo performance > "$cpu" 2>/dev/null || true
done
echo "  ✅ Governor=performance en todos los cores"

cat > /etc/systemd/system/cpu-performance-governor.service << 'EOF'
[Unit]
Description=CPU governor performance
After=multi-user.target
[Service]
Type=oneshot
ExecStart=/bin/bash -c 'for f in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do echo performance > "$f" 2>/dev/null || true; done'
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
EOF
systemctl enable cpu-performance-governor.service > /dev/null 2>&1 && \
    echo "  ✅ cpu-performance-governor.service habilitado (persistente)" || true

# ─────────────────────────────────────────────────────────────
# 5. FRECUENCIA GPU xe — fijar al máximo disponible
# ─────────────────────────────────────────────────────────────
echo ""
echo "[ 5/5 ] Frecuencia iGPU Arc ARL → máximo..."

FREQ_APPLIED=false
for card in /sys/class/drm/card*/; do
    for gt in "${card}gt/gt"*/; do
        [[ -d "$gt" ]] || continue
        MAX_F=$(cat "${gt}rps_max_freq_mhz" 2>/dev/null || echo "")
        [[ -z "$MAX_F" ]] && continue
        # Intentar subir min al max para fijar frecuencia
        echo "$MAX_F" > "${gt}rps_min_freq_mhz" 2>/dev/null && \
            echo "  ✅ GPU freq fijada a ${MAX_F} MHz (${gt})" && FREQ_APPLIED=true || \
            echo "  ⚠  No se pudo escribir ${gt}rps_min_freq_mhz"
    done
done
$FREQ_APPLIED || echo "  ℹ  xe gestiona frecuencia dinámicamente (normal en este driver)"

# ─────────────────────────────────────────────────────────────
# RESUMEN FINAL
# ─────────────────────────────────────────────────────────────
echo ""
echo "[ Estado DESPUÉS ]"
echo "  CPU governor : $(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null || echo 'n/a')"
echo "  swappiness   : $(cat /proc/sys/vm/swappiness)"
echo "  max_map_count: $(cat /proc/sys/vm/max_map_count)"
echo "  THP          : $(cat /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null | grep -o '\[.*\]')"
echo "  COOPMAT .desktop: $(grep -o 'GGML_VK_DISABLE_COOPMAT=[01]' "$DESKTOP_FILE")"

echo ""
echo "════════════════════════════════════════════════════════"
echo "✅ Step 3 completado — TODO aplicado automáticamente"
echo "════════════════════════════════════════════════════════"
echo ""
echo "  ÚNICO paso necesario: reiniciar LM Studio"
echo ""
echo "  Opción A — cerrar y abrir desde el lanzador de apps (automático)"
echo "  Opción B — desde terminal:"
echo "    pkill -f LM-Studio && sleep 2 && sudo -u arkantu DISPLAY=:0 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus $APPIMAGE_PATH --no-sandbox &"
echo ""
echo "  Tras reiniciar, mide tok/s con:"
echo "    grep 'eval time' ~/.lmstudio/server-logs/\$(date +%Y-%m)/\$(date +%Y-%m-%d).*.log | tail -5"
echo ""
echo "  Baseline previo: ~4.3–5.3 t/s"
echo "  Objetivo CoopMat: ~8–15 t/s"
echo ""
echo "  Para revertir todo: sudo ./step3_vulkan_tune.sh --revert"
