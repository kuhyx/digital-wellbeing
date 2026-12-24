#!/bin/bash
# Thorium browser launcher for Fitatu website
# Created by setup_thorium_startup.sh on Wed Jul 30 21:55:47 CEST 2025

# Set up environment
export DISPLAY=:0
export HOME="/home/kuchy"

# Function to wait for X11 server and desktop environment
wait_for_desktop() {
    local max_attempts=30
    local attempt=0
    
    echo "Waiting for X11 server and window manager to be ready..." >&2
    
    # Wait for X11 server
    while [[ $attempt -lt $max_attempts ]]; do
        if xset q &>/dev/null 2>&1; then
            echo "X11 server is ready" >&2
            break
        fi
        sleep 1
        ((attempt++))
    done
    
    if [[ $attempt -eq $max_attempts ]]; then
        echo "Timeout waiting for X11 server" >&2
        return 1
    fi
    
    # Quick check for window manager (no waiting loop)
    if pgrep -x i3 >/dev/null 2>&1; then
        echo "i3 window manager detected and running" >&2
    elif pgrep -x "i3wm" >/dev/null 2>&1; then
        echo "i3wm window manager detected and running" >&2
    elif wmctrl -m >/dev/null 2>&1; then
        echo "Window manager detected via wmctrl" >&2
    else
        echo "Window manager not detected, proceeding anyway" >&2
    fi
    
    return 0
}

# Function to launch browser
launch_browser() {
    # Thorium is on kuhy's ban list (2026-12-24): once it is removed, use the default browser.
    local browser=thorium-browser
    command -v "$browser" &>/dev/null || browser=xdg-open
    echo "Launching Fitatu with ${browser}..." >&2
    
    # Try to launch browser as the original user
    if command -v sudo &>/dev/null && [[ -n "kuchy" ]]; then
        sudo -u "kuchy" env DISPLAY=:0 HOME="/home/kuchy" "$browser" "https://www.fitatu.com/app/planner" &
    else
        "$browser" "https://www.fitatu.com/app/planner" &
    fi
    
    local browser_pid=$!
    echo "Browser launched with PID: $browser_pid" >&2
    
    return 0
}

# Main execution
echo "$(date): Starting Thorium-Fitatu launcher" >&2

if wait_for_desktop; then
    launch_browser
    echo "$(date): browser launch completed" >&2
else
    echo "$(date): Failed to launch - desktop environment not ready" >&2
    exit 1
fi
