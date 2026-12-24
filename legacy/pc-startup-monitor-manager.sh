#!/bin/bash
# PC Startup Monitor Manager
# Provides easy management of the PC startup monitoring feature

TIMER_NAME="pc-startup-monitor.timer"
SERVICE_NAME="pc-startup-monitor.service"

show_status() {
    echo "PC Startup Monitor Status"
    echo "========================"
    
    if systemctl is-enabled "$TIMER_NAME" &>/dev/null; then
        echo "Status: ENABLED"
        if systemctl is-active "$TIMER_NAME" &>/dev/null; then
            echo "Timer: ACTIVE"
        else
            echo "Timer: INACTIVE"
        fi
    else
        echo "Status: NOT ENABLED"
    fi
    
    echo ""
    echo "Next check scheduled:"
    systemctl list-timers "$TIMER_NAME" --no-pager 2>/dev/null | grep "$TIMER_NAME" || echo "Timer not active"
    
    echo ""
    echo "Recent logs:"
    journalctl -t pc-startup-monitor --no-pager -n 10 2>/dev/null || echo "No recent logs"
}

test_now() {
    echo "Running startup monitor check now..."
    /usr/local/bin/pc-startup-check.sh
}

case "$1" in
    "status")
        show_status
        ;;
    "logs")
        echo "PC Startup Monitor Logs"
        echo "======================"
        journalctl -t pc-startup-monitor --no-pager -n 30
        ;;
    "test")
        test_now
        ;;
    *)
        echo "PC Startup Monitor Manager"
        echo "Usage: $0 {status|logs|test}"
        echo ""
        echo "Commands:"
        echo "  status   - Show current status and next check time"
        echo "  logs     - Show recent monitoring logs"
        echo "  test     - Run a startup check now (for testing)"
        echo ""
        show_status
        ;;
esac
