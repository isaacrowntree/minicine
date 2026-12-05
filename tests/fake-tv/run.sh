#!/bin/sh
# Starts the fake TV in Docker, advertising this machine's LAN address so go2tv (on the host) and the TV can reach each other.
#   tests/fake-tv/run.sh        then: docker logs -f minicine-fake-tv
cd "$(dirname "$0")"
IP=${HOST_IP:-$(ipconfig getifaddr en0 2>/dev/null || hostname -I 2>/dev/null | cut -d' ' -f1)}
docker rm -f minicine-fake-tv >/dev/null 2>&1
docker run -d --name minicine-fake-tv -e HOST_IP="$IP" -p 8200:8200 -p 1900:1900/udp -v "$PWD:/app:ro" python:3.12-alpine python -u /app/fake_tv.py >/dev/null
echo "Fake TV: http://$IP:8200/description.xml"
