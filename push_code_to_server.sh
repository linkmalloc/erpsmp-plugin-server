#!/bin/bash
set -e

SERVER="ubuntu@52.201.251.127"
KEY=".secret/erpsmp-dev.pem"
CS_FILE="plugins/money/src/main/java/net/theerpsmp/plugin/CustomScoreboard.java"

# Guard against IDE diff-preview truncation or corrupted buffer overwriting CustomScoreboard.java
if grep -q "truncated for diff preview" "$CS_FILE" 2>/dev/null || [ "$(wc -l < "$CS_FILE")" -lt 18000 ] || ! python3 -c 's=open("'"$CS_FILE"'").read(); exit(0 if s.count("{")==s.count("}") else 1)' 2>/dev/null; then
    echo "[INFO] Restoring clean CustomScoreboard.java from git HEAD before upload..."
    git show HEAD:"$CS_FILE" > "$CS_FILE"
fi

echo "[1/4] Uploading plugin source and startup script to server..."
scp -r -i "$KEY" plugins/money "$SERVER:~/theerpdevs/"
scp -i "$KEY" start_mc_server.sh "$SERVER:~/mc-server/"

echo "[2/4] Updating Geyser NetherNet config, dependencies, and firewall on server..."
ssh -i "$KEY" "$SERVER" 'bash -s' << 'EOF'
set -e

# Ensure OpenSSL 3 is installed (required by Geyser NetherNet native library)
if ! dpkg -s libssl3 >/dev/null 2>&1 && ! dpkg -s libssl3t64 >/dev/null 2>&1; then
    sudo apt-get update -y && (sudo apt-get install -y libssl3 || sudo apt-get install -y libssl3t64) || true
fi

# Ensure host firewall allows both TCP (NetherNet signaling) and UDP (WebRTC gameplay) on 19132
if command -v ufw >/dev/null 2>&1 && sudo ufw status | grep -q "Status: active"; then
    sudo ufw allow 19132/tcp >/dev/null 2>&1 || true
    sudo ufw allow 19132/udp >/dev/null 2>&1 || true
fi

cd ~/mc-server
chmod +x start_mc_server.sh start.sh 2>/dev/null || true
screen -wipe >/dev/null 2>&1 || true

# Prevent plugins/Geyser.jar from conflicting with geyser-standalone
if [ -d "geyser-standalone" ] && [ -f "plugins/Geyser.jar" ]; then
    mkdir -p ~/geyser-backup
    mv plugins/Geyser.jar ~/geyser-backup/Geyser.jar.plugin.$(date +%s)
fi

# Ensure ProtocolLib, VaultUnlocked, and SellGui-v2.4 are installed in ~/mc-server/plugins/
if ! ls plugins/ProtocolLib*.jar >/dev/null 2>&1; then
    echo "[INFO] Downloading ProtocolLib 5.4.0..."
    curl -fsSL -o plugins/ProtocolLib.jar "https://github.com/dmulloy2/ProtocolLib/releases/download/5.4.0/ProtocolLib.jar"
fi
if ! ls plugins/Vault*.jar >/dev/null 2>&1; then
    echo "[INFO] Downloading VaultUnlocked 2.20.3..."
    curl -fsSL -o plugins/VaultUnlocked-2.20.3.jar "https://cdn.modrinth.com/data/ayRaM8J7/versions/qZgRzoYs/VaultUnlocked-2.20.3.jar"
fi
if ! ls plugins/SellGui*.jar >/dev/null 2>&1; then
    echo "[INFO] Downloading SellGui v2.4..."
    curl -fsSL -o plugins/SellGui-v2.4.jar "https://cdn.modrinth.com/data/FSOCIrZt/versions/CPTyAH7O/SellGui-v2.4.jar"
fi

# Disable SellGui's built-in scoreboard so only ErpScoreboard displays
mkdir -p plugins/SellGui
if [ -f plugins/SellGui/scoreboard.yml ]; then
    sed -i 's/^enabled:.*/enabled: false/' plugins/SellGui/scoreboard.yml
else
    cat << 'SBEOF' > plugins/SellGui/scoreboard.yml
enabled: false
title: "&7{player}"
refresh-interval-ticks: 40
lines:
  - "&a$ &f{balance}"
SBEOF
fi

# Sync /shop item prices into plugins/SellGui/items.yml so /sell matches /shop
if [ -f plugins/SellGui/items.yml ]; then
    python3 - << 'PYEOF'
import re
shop_prices = {
    "SHULKER_BOX": "800.0",
    "ENDER_CHEST": "1200.0",
    "ENDER_PEARL": "75.0",
    "CHORUS_FRUIT": "50.0",
    "TOTEM_OF_UNDYING": "1500.0",
    "WIND_CHARGE": "75.0",
    "END_CRYSTAL": "500.0",
    "OBSIDIAN": "500.0",
    "GOLDEN_APPLE": "500.0",
    "RESPAWN_ANCHOR": "500.0",
    "GLOWSTONE": "100.0",
    "EXPERIENCE_BOTTLE": "750.0",
    "COBWEB": "100.0",
    "COOKED_BEEF": "100.0",
    "COOKED_PORKCHOP": "50.0",
    "BREAD": "25.0",
    "GOLDEN_CARROT": "125.0",
}
with open("plugins/SellGui/items.yml", "r") as f:
    content = f.read()
for item, price in shop_prices.items():
    pat = rf'^(\s*{item}:\s*).*$'
    if re.search(pat, content, flags=re.MULTILINE):
        content = re.sub(pat, rf'\g<1>{price}', content, flags=re.MULTILINE)
    else:
        content = re.sub(r'^(prices:\s*\n)', rf'\1  {item}: {price}\n', content, count=1, flags=re.MULTILINE)
with open("plugins/SellGui/items.yml", "w") as f:
    f.write(content)
print("[INFO] Synced /shop prices to plugins/SellGui/items.yml")
PYEOF
fi

# Regenerate a clean Geyser config.yml if current one has YAML syntax errors
cd ~/mc-server/geyser-standalone
AUTH_TYPE="offline"
if [ -f "config.yml" ]; then
    OLD_AUTH=$(grep -E '^\s*auth-type:\s*' config.yml | head -n 1 | awk '{print $2}' || true)
    [ -n "$OLD_AUTH" ] && AUTH_TYPE="$OLD_AUTH"
    cp config.yml config.yml.bak.$(date +%s)
fi

# Test if current config.yml parses; if not (or if missing), regenerate cleanly
if [ ! -f "config.yml" ] || ! python3 -c 'import yaml, sys; yaml.safe_load(open(sys.argv[1]))' config.yml 2>/dev/null; then
    echo "[INFO] Regenerating clean Geyser config.yml..."
    rm -f config.yml
    if [ ! -f "Geyser.jar" ]; then
        curl -fsSL -o Geyser.jar "https://download.geysermc.org/v2/projects/geyser/versions/latest/builds/latest/downloads/standalone"
    fi
    timeout 8 java -Xmx512M -Xms256M -jar Geyser.jar --nogui >/dev/null 2>&1 || true
fi

# Safely update transport, clone-remote-port, and auth-type in config.yml
if [ -f "config.yml" ]; then
    python3 - "$AUTH_TYPE" << 'PYEOF'
import re, sys
auth_type = sys.argv[1]
with open("config.yml", "r") as f:
    content = f.read()

content = re.sub(r'(^\s*clone-remote-port:\s*).*$', r'\g<1>false', content, flags=re.MULTILINE)
content = re.sub(r'(^\s*auth-type:\s*).*$', r'\g<1>' + auth_type, content, flags=re.MULTILINE)
if re.search(r'^\s*transport:\s*', content, flags=re.MULTILINE):
    content = re.sub(r'(^\s*transport:\s*).*$', r'\g<1>nethernet', content, count=1, flags=re.MULTILINE)
else:
    content = re.sub(r'(^\s*port:\s*19132\s*\n)', r'\1  transport: nethernet\n', content, count=1, flags=re.MULTILINE)

with open("config.yml", "w") as f:
    f.write(content)
PYEOF
fi

echo "[3/4] Building ScoreboardPlugin on server..."
cd ~/theerpdevs/money
mvn clean package -DskipTests
cp target/ScoreboardPlugin-1.0-SNAPSHOT.jar ~/mc-server/plugins/

echo "[4/4] Restarting Minecraft & Geyser servers in ~/mc-server..."
cd ~/mc-server
./start_mc_server.sh

echo "[INFO] Waiting up to 35s for Paper (25565) and Geyser TCP+UDP (19132)..."
for i in $(seq 1 18); do
    sleep 2
    if ss -tlpn 2>/dev/null | grep -q ":19132"; then
        break
    fi
done

echo "[INFO] Ports currently listening:"
ss -tulpn 2>/dev/null | grep -E ":(25565|19132)" || true

if ! ss -tlpn 2>/dev/null | grep -q ":19132"; then
    echo "[ERROR] TCP 19132 is NOT listening!"
    echo "--- ~/mc-server/geyser-standalone/logs/latest.log ---"
    tail -n 35 ~/mc-server/geyser-standalone/logs/latest.log 2>/dev/null || true
    exit 1
fi
EOF

echo "[INFO] Verifying external TCP 19132 reachability..."
if nc -zv -G 4 52.201.251.127 19132 >/dev/null 2>&1; then
    echo "[SUCCESS] TCP port 19132 is open and reachable on 52.201.251.127! Bedrock players can now join."
else
    echo "[WARN] Geyser bound TCP 19132 locally, but external TCP 19132 failed."
fi
