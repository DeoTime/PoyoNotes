#!/bin/sh
# Builds and starts the signer. certs/ and signer.env stay on this machine: never commit them. See ../README.md.
set -e
cd "$(dirname "$0")"
chmod 700 certs && chmod 600 certs/*
mkdir -p out asked && chmod 755 out
# The notes server is another user, and writes here that a build is out.
chmod 777 asked
docker build -q -t ipa-signer .
docker rm -f ipa-signer >/dev/null 2>&1 || true
docker run -d --name ipa-signer --restart unless-stopped --user "$(id -u):$(id -g)" --env-file signer.env \
  -v "$PWD/certs:/certs:ro" -v "$PWD/out:/out" -v "$PWD/asked:/asked:ro" --read-only --tmpfs /tmp:size=512m,mode=1777,noexec,nosuid,nodev \
  --cap-drop ALL --security-opt no-new-privileges:true --memory 1g --cpus 1 --pids-limit 64 \
  --log-driver json-file --log-opt max-size=1m --log-opt max-file=2 ipa-signer
