#!/usr/bin/env bash
# Shared by tests/smoke.sh and tests/canary.sh: the private daemon socket, its live probe and the env scrub. Source it; it only defines SOCK and functions.
SOCK=doom-smoke

# daemon_live: succeeds when a daemon already answers on $SOCK.
daemon_live() { emacsclient -s "$SOCK" --eval t >/dev/null 2>&1; }

# scrub_doom_env: forget inherited Doom dirs so each script's own settings apply.
scrub_doom_env() { unset DOOMLOCALDIR DOOMPROFILE; }
