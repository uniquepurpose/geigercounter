#!/usr/bin/env bash
#
# geigercounter2mqtt.sh
#
# Reads the CSV output of the MightyOhm Geiger counter (via
# geigercounter_readserial.py, RS232) and publishes each
# measurement as its own topic on an MQTT broker (TLS + user/password),
# and additionally pushes cpm/usv as a JSON payload via HTTPS POST
# to a PHP receiver script.
#
# Expected CSV format per line, e.g.:
#   CPS, 0, CPM, 11, uSv/hr, 0.06, SLOW
#
# Published MQTT topics:
#   geigercounter/location1/cps
#   geigercounter/location1/cpm
#   geigercounter/location1/usvh
#   geigercounter/location1/mode
#
# HTTP payload per push (JSON):
#   {"cpm":11,"usv":0.06,"ts":<unix-time>}
#
# The receiver stores the last value and serves it as JSON:
#   GET <HTTP_URL base>/api/geiger/latest
#
# Prerequisites:
#   sudo apt install mosquitto-clients curl
#
# Configuration:
#   All sensitive values (broker, credentials, ports, topics, receiver
#   URL, token) live in a .env file next to this script. Copy
#   .env.example to .env and adjust the values.
#
# Usage:
#   chmod +x geigercounter2mqtt.sh
#   ./geigercounter2mqtt.sh
#
# For continuous operation, it is best to set it up as a systemd service
# (see the comment at the end of the file).

set -uo pipefail   # kein "-e", da mosquitto_pub/curl-Fehler selbst abgefangen werden

### ------------------------- Konfiguration -------------------------

# Path to Python-Script
PYTHON_SCRIPT="/home/grizzly/geigercounter/geigercounter_readserial.py"

# Sensitive configuration from .env next to this script
ENV_FILE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/.env"
if [[ ! -f "$ENV_FILE" ]]; then
    echo "ERROR: ${ENV_FILE} not found. Copy .env.example to .env and adjust the values." >&2
    exit 1
fi
# shellcheck source=/dev/null
source "$ENV_FILE"

# CA certificate for TLS
#  - public CA: Systemstore, example: /etc/ssl/certs/ca-certificates.crt
#  - for self-signed Broker certificate: Path to your own CA file
MQTT_CAFILE="/etc/ssl/certs/ca-certificates.crt"

# QoS-Level (0, 1 oder 2)
MQTT_QOS=0

# Timeout for curl (seconds)
HTTP_TIMEOUT=5

# Pause between calls to PYTHON_SCRIPT (seconds). Since the script
# blocks anyway until the next serial line, usually a small
# value is sufficient to prevent CPU spinning in case of errors
# (e.g., port occupied).
RESTART_DELAY=0.2

### --------------------------- Funktionen ---------------------------

publish() {
    local subtopic="$1"
    local value="$2"

    mosquitto_pub \
        -h "$MQTT_HOST" \
        -p "$MQTT_PORT" \
        -u "$MQTT_USER" \
        -P "$MQTT_PASS" \
        --cafile "$MQTT_CAFILE" \
        -q "$MQTT_QOS" \
        -t "${MQTT_TOPIC_BASE}/${subtopic}" \
        -m "$value"

    if [[ $? -ne 0 ]]; then
        echo "$(date '+%Y-%m-%d %H:%M:%S') WARN: mosquitto_pub fehlgeschlagen (Topic: ${subtopic}, Wert: ${value})" >&2
    fi
}

http_push() {
    local cpm="$1"
    local usv="$2"

    # JSON-Payload: {"cpm":11,"usv":0.06,"ts":<unix-time>}
    local payload
    payload=$(printf '{"cpm":%s,"usv":%s,"ts":%s}' "$cpm" "$usv" "$(date +%s)")

    # curl: silent, short timeout, fail on HTTP errors
    local response
    if ! response=$(curl \
            -sS \
            -m "$HTTP_TIMEOUT" \
            -X POST "$HTTP_URL" \
            -H "Authorization: Bearer ${HTTP_TOKEN}" \
            -H "Content-Type: application/json" \
            -d "$payload"); then
        echo "$(date '+%Y-%m-%d %H:%M:%S') WARN: curl fehlgeschlagen (CPM: ${cpm}, uSv/hr: ${usv})" >&2
        return 1
    fi

    # Expected response: {"status":"ok"}
    if [[ "$response" != *'"status":"ok"'* ]]; then
        echo "$(date '+%Y-%m-%d %H:%M:%S') WARN: unerwartete Serverantwort: ${response}" >&2
        return 1
    fi
}

trim() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

### ---------------------------- Hauptteil ----------------------------

echo "Starting geigercounter2mqtt.sh ..."

while true; do
    line=$(python3 "$PYTHON_SCRIPT" 2>/dev/null)

    if [[ -n "$line" ]]; then
        IFS=',' read -r _ raw_cps _ raw_cpm _ raw_usvh raw_mode <<< "$line"

        cps=$(trim "$raw_cps")
        cpm=$(trim "$raw_cpm")
        usvh=$(trim "$raw_usvh")
        mode=$(trim "$raw_mode")

        # Zeile überspringen, falls Parsing fehlschlägt / unvollständig ist
        if [[ -n "$cps" && -n "$cpm" && -n "$usvh" ]]; then
            # MQTT: jede Messgröße als eigenes Topic
            publish "cps"  "$cps"
            publish "cpm"  "$cpm"
            publish "usvh" "$usvh"
            publish "mode" "$mode"

            # HTTP-POST: cpm und usv als JSON an den PHP-Empfänger
            http_push "$cpm" "$usvh"
        fi
    fi

    sleep "$RESTART_DELAY"
done

# --- Optional: systemd-Service für Dauerbetrieb ---
# File /etc/systemd/system/geigercounter-mqtt.service:
#
#   [Unit]
#   Description=Geigerzähler -> MQTT + HTTP Bridge
#   After=network-online.target
#   Wants=network-online.target
#
#   [Service]
#   ExecStart=/home/grizzly/geigercounter/geigercounter2mqtt.sh
#   Restart=always
#   RestartSec=5
#   User=grizzly
#
#   [Install]
#   WantedBy=multi-user.target
#
# Activate by:
#   sudo systemctl daemon-reload
#   sudo systemctl enable --now geigercounter-mqtt.service
