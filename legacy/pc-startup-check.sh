#!/bin/bash
# PC Startup Time Monitor Check Script
# Monitors if PC was turned on during expected hours on specific days

# Function to check if today is a monitored day
is_monitored_day() {
    local day_of_week=$(date +%u)  # 1=Monday, 7=Sunday
    
    # Check if today is Monday (1), Friday (5), Saturday (6), or Sunday (7)
    if [[ "$day_of_week" == "1" ]] || [[ "$day_of_week" == "5" ]] || [[ "$day_of_week" == "6" ]] || [[ "$day_of_week" == "7" ]]; then
        return 0  # Yes, it's a monitored day
    else
        return 1  # No, it's not a monitored day
    fi
}

# Function to check if current time is between 5AM and 8AM
is_current_time_in_window() {
    local current_hour=$(date +%H)
    local current_hour_num=$((10#$current_hour))
    
    if [[ $current_hour_num -ge 5 ]] && [[ $current_hour_num -lt 8 ]]; then
        return 0  # Yes, current time is in the 5AM-8AM window
    else
        return 1  # No, current time is outside the window
    fi
}

# Function to check if PC was booted between 5AM-8AM today
was_booted_in_window_today() {
    local today=$(date +%Y-%m-%d)
    
    # Calculate boot time from uptime
    local uptime_seconds=$(awk '{print int($1)}' /proc/uptime 2>/dev/null || echo "0")
    local boot_time=$(date -d "@$(($(date +%s) - uptime_seconds))" +"%Y-%m-%d %H:%M:%S")
    
    # Check if boot time is from today
    local boot_date=$(echo "$boot_time" | cut -d' ' -f1)
    if [[ "$boot_date" != "$today" ]]; then
        return 1  # Not booted today
    fi
    
    # Extract hour from boot time
    local boot_hour=$(echo "$boot_time" | cut -d' ' -f2 | cut -d':' -f1)
    local boot_hour_num=$((10#$boot_hour))
    
    # Check if boot time was between 5AM and 8AM
    if [[ $boot_hour_num -ge 5 ]] && [[ $boot_hour_num -lt 8 ]]; then
        return 0  # Yes, booted in window
    else
        return 1  # No, not booted in window
    fi
}

# Function to show notification/warning
show_startup_warning() {
    local day_name=$(date +%A)
    local current_time=$(date +"%H:%M")
    local today=$(date +%Y-%m-%d)
    
    echo "⚠️  PC STARTUP TIME WARNING"
    echo "Date: $today ($day_name)"
    echo "Current time: $current_time"
    echo "This PC was expected to be turned on between 5:00 AM and 8:00 AM today, but was not."
    
    # Log the warning
    logger -t pc-startup-monitor "WARNING: PC was not turned on during expected window (5AM-8AM) on $day_name $today"
}

# Main logic
echo "$(date): PC Startup Monitor Check"
logger -t pc-startup-monitor "Running startup time check at $(date)"

# Step 0: Check if today is a monitored day
if ! is_monitored_day; then
    day_name=$(date +%A)
    echo "$(date): Today is $day_name - not a monitored day. Skipping check."
    logger -t pc-startup-monitor "Skipping check - today ($day_name) is not a monitored day"
    exit 0
fi

# Step 1 & 2: Check if current time is between 5AM and 8AM
if is_current_time_in_window; then
    echo "$(date): Current time is within 5AM-8AM window. No action needed."
    logger -t pc-startup-monitor "Current time is within monitored window (5AM-8AM) - no action needed"
    exit 0
fi

# Step 4: Check if PC was turned on between 5AM-8AM today
if was_booted_in_window_today; then
    echo "$(date): PC was booted in expected window (5AM-8AM). All good."
    logger -t pc-startup-monitor "PC was booted in expected window (5AM-8AM) - compliance OK"
else
    echo "$(date): PC was NOT booted in expected window (5AM-8AM). Showing warning."
    show_startup_warning
fi
