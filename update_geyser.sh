#!/bin/bash
set -e

SERVER="ubuntu@52.201.251.127"
KEY=".secret/erpsmp-dev.pem"

echo "[1/3] Stopping Geyser Standalone..."
ssh -i "$KEY" "$SERVER" 'bash -s' << 'EOF'
set -e
cd ~/mc-server

screen -wipe >/dev/null 2>&1 || true
screen -ls | grep -E "[0-9]+\.geyser" | awk '{print $1}' | while read -r s; do
    screen -S "$s" -X quit || true
done
pkill -9 -f "Geyser.jar" >/dev/null 2>&1 || true
sleep 1

echo "[2/3] Downloading latest Geyser.jar..."
curl -fsSL -o geyser-standalone/Geyser.jar.tmp "https://download.geysermc.org/v2/projects/geyser/versions/latest/builds/latest/downloads/standalone"
mv geyser-standalone/Geyser.jar.tmp geyser-standalone/Geyser.jar

PUBLIC_IP=$(curl -fsSL --max-time 3 https://checkip.amazonaws.com 2>/dev/null | tr -d '[:space:]' || true)
[ -z "$PUBLIC_IP" ] && PUBLIC_IP="52.201.251.127"

echo "[3/3] Starting updated Geyser Standalone (advertising $PUBLIC_IP)..."
screen -dmS geyser bash -c "cd ~/mc-server/geyser-standalone && while true; do java -Xmx512M -Xms256M -DgeyserAdvertiseAddresses=$PUBLIC_IP -jar Geyser.jar --nogui; sleep 3; done"

for i in $(seq 1 10); do
    sleep 2
    if ss -tlpn 2>/dev/null | grep -q ":19132"; then
        break
    fi
done
ss -tulpn 2>/dev/null | grep ":19132" || true
EOF

echo "[DONE] Geyser updated and restarted!"
