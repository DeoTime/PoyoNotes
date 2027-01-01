#!/bin/sh
# Asks for the app password, tries it with Gmail and keeps it on this machine. --off takes it away.
set -e
umask 077
cd "$(dirname "$0")"
if [ "$1" = --off ]; then
  rm -f secret/password secret/new
  echo 'The mailbox is no longer read. Delete the app password in your Google account too.'
  exit 0
fi
trap 'stty echo 2>/dev/null || true; rm -f secret/new' EXIT
trap 'exit 1' HUP INT TERM
printf 'App password for %s (it stays hidden): ' "$(sed -n 's/^ADDRESS=//p' mail.env)"
stty -echo 2>/dev/null || true
read -r typed
stty echo 2>/dev/null || true
echo
# Copied from Google's page it has spaces in it, and not always plain ones.
printf '%s' "$typed" | LC_ALL=C tr -cd '!-~' > secret/new
typed=
# An app password has 16 letters. The account's own password never belongs here.
if ! grep -qE '^[A-Za-z]{16}$' secret/new; then
  echo 'That isn’t an app password, which has 16 letters. Nothing was kept.'
  exit 1
fi
docker exec notes-mail python -I /app/mail.py check /secret/new
mv secret/new secret/password
echo 'All set. Emails from now on are looked at, older ones never.'
