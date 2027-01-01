#!/bin/sh
# Builds and starts the mailbox reader. mail.env and secret/ stay on this machine: never commit them. See ../README.md.
set -e
cd "$(dirname "$0")"
chmod 700 . && chmod 600 mail.env
mkdir -p secret state drop && chmod 700 secret state
# The notes server is another user, and takes what is left here.
chmod 777 drop
docker build -q -t notes-mail .
docker rm -f notes-mail >/dev/null 2>&1 || true
docker run -d --name notes-mail --restart unless-stopped --user "$(id -u):$(id -g)" --env-file mail.env \
  -v "$PWD/secret:/secret:ro" -v "$PWD/state:/state" -v "$PWD/drop:/drop" --read-only --tmpfs /tmp:size=16m,noexec,nosuid,nodev \
  --cap-drop ALL --security-opt no-new-privileges:true --memory 384m --cpus 0.5 --pids-limit 32 \
  --log-driver json-file --log-opt max-size=1m --log-opt max-file=2 notes-mail
