#!/usr/bin/env bash
# DeskPod XFCE session startup script.
# Strips orchestration DP_* variables and stray IME variables before launching XFCE.

# 1. Strip all DP_* host/orchestration environment variables from the desktop session
while IFS='=' read -r name _; do
  case "${name}" in
    DP_*) unset "${name}" ;;
  esac
done < <(env)

# 2. Ensure no local IME framework intercepts browser-native host input
unset GTK_IM_MODULE QT_IM_MODULE XMODIFIERS SDL_IM_MODULE GLFW_IM_MODULE IM_CONFIG_PHASE

# 3. Clean US English session locale
export LANG="${LANG:-en_US.UTF-8}"
export LC_ALL="${LC_ALL:-en_US.UTF-8}"
export LANGUAGE="en_US:en"

# 4. Start audio daemon if provided by base image
if [ -x /startpulse.sh ]; then
  /startpulse.sh &
fi

# 5. Initialize X11 US keymap (required for Selkies XTEST uppercase/modifier input)
#    and disable screen blanking / DPMS.
setxkbmap -layout us 2>/dev/null || true
xset s off -dpms 2>/dev/null || true
if [ -x /usr/local/bin/deskpod-keyfix ]; then
  /usr/local/bin/deskpod-keyfix --reset 2>/dev/null || true
fi

# 6. Launch XFCE4 session
if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ] && command -v dbus-launch >/dev/null 2>&1; then
  exec dbus-launch --exit-with-session /usr/bin/xfce4-session
fi

exec /usr/bin/xfce4-session
