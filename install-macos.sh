#!/bin/bash
# rest. installer for macOS (launchd). Compatible with the system bash 3.2.

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LABEL="home.rest.server"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
DOMAIN="gui/$(id -u)"
HOST_NAME="rest.home"
PORT=8000
PROFILE_DIR="$DIR/firefox-setup-profile"
VENV_DIR="$DIR/.venv"
LOG_FILE="$DIR/server.log"
PYTHON=""
FIREFOX=""

GREEN='\033[0;32m'; RED='\033[0;31m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; NC='\033[0m'

say()   { echo -e "${2:-$CYAN}$1${NC}"; }
fail()  { say "Error: $1" "$RED"; return 1; }
pause_menu() { read -r -p "Press Enter to return to menu..."; }

is_loaded()  { launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1; }
port_busy()  { lsof -nP -iTCP:$PORT -sTCP:LISTEN >/dev/null 2>&1; }
hosts_has_entry() { grep -qE "^[^#]*[[:space:]]rest\.home([[:space:]]|$)" /etc/hosts; }
flush_dns()  { sudo dscacheutil -flushcache; sudo killall -HUP mDNSResponder 2>/dev/null; }

wait_for_server() {
    local i
    for i in $(seq 1 40); do
        ( exec 3<>/dev/tcp/127.0.0.1/$PORT ) 2>/dev/null && return 0
        sleep 0.5
    done
    return 1
}

stop_service() {
    is_loaded || return 0
    launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null
    local i
    for i in $(seq 1 20); do is_loaded || return 0; sleep 0.25; done
    return 1
}

start_service() {
    if ! is_loaded; then
        port_busy && { fail "port $PORT is already used by another program."; return 1; }
        launchctl enable "$DOMAIN/$LABEL"
        launchctl bootstrap "$DOMAIN" "$PLIST" || return 1
    fi
    launchctl kickstart "$DOMAIN/$LABEL" >/dev/null 2>&1
    wait_for_server
}

ensure_python() {
    # /usr/bin/python3 can be a stub without the Command Line Tools, so run it
    if ! python3 -c 'import venv' >/dev/null 2>&1; then
        if command -v brew >/dev/null 2>&1; then
            brew install python
        else
            xcode-select --install 2>/dev/null
            fail "Python 3 is missing. Finish installing the Command Line Tools, then retry."
            return 1
        fi
    fi
    python3 -c 'import venv' >/dev/null 2>&1 || { fail "Python 3 not available."; return 1; }
    PYTHON="$(command -v python3)"

    if [ -f "$DIR/requirements.txt" ]; then
        [ -x "$VENV_DIR/bin/python" ] || "$PYTHON" -m venv "$VENV_DIR" || { fail "could not create venv."; return 1; }
        "$VENV_DIR/bin/python" -m pip install -r "$DIR/requirements.txt" || { fail "module installation failed."; return 1; }
        PYTHON="$VENV_DIR/bin/python"
    fi
}

find_firefox() {
    local app
    for app in /Applications "$HOME/Applications"; do
        FIREFOX="$app/Firefox.app/Contents/MacOS/firefox"
        [ -x "$FIREFOX" ] && return 0
    done
    return 1
}

ensure_firefox() {
    find_firefox && return 0
    command -v brew >/dev/null 2>&1 && brew install --cask firefox
    find_firefox || { fail "Firefox not found. Install it from mozilla.org and retry."; return 1; }
}

xml() { printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }

write_plist() {
    mkdir -p "$HOME/Library/LaunchAgents"
    cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$LABEL</string>
    <key>ProgramArguments</key>
    <array><string>$(xml "$PYTHON")</string><string>-u</string><string>server.py</string></array>
    <key>WorkingDirectory</key><string>$(xml "$DIR")</string>
    <key>EnvironmentVariables</key>
    <dict><key>REST_NO_BROWSER</key><string>1</string></dict>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
    <key>StandardOutPath</key><string>$(xml "$LOG_FILE")</string>
    <key>StandardErrorPath</key><string>$(xml "$LOG_FILE")</string>
</dict>
</plist>
EOF
    plutil -lint "$PLIST" >/dev/null
}

launch_setup() {
    local url="http://127.0.0.1:$PORT/setup.html"
    hosts_has_entry && url="http://$HOST_NAME:$PORT/setup.html"
    if [ -n "$SSH_CONNECTION" ]; then
        say "Remote session. Open this on the Mac: $url" "$YELLOW"
        return
    fi
    rm -rf "$PROFILE_DIR"; mkdir -p "$PROFILE_DIR"
    cat > "$PROFILE_DIR/user.js" <<'EOF'
user_pref("browser.shell.checkDefaultBrowser", false);
user_pref("browser.startup.homepage_override.mstone", "ignore");
user_pref("browser.aboutwelcome.enabled", false);
user_pref("trailhead.firstrun.didSeeAboutWelcome", true);
user_pref("datareporting.policy.dataSubmissionEnabled", false);
user_pref("signon.rememberSignons", false);
user_pref("browser.tabs.warnOnClose", false);
user_pref("dom.security.https_only_mode", false);
EOF
    say "Close the setup window with Cmd+Q when you are done." "$YELLOW"
    "$FIREFOX" -no-remote -profile "$PROFILE_DIR" -kiosk "$url" >/dev/null 2>&1
    sleep 1
    while pgrep -f "$PROFILE_DIR" >/dev/null 2>&1; do sleep 1; done
    rm -rf "$PROFILE_DIR"
}

install_rest() {
    say "Installing..."
    [ -f "$DIR/server.py" ] || { fail "server.py not found in $DIR"; return; }
    case "$DIR/" in
        "$HOME/Desktop/"*|"$HOME/Documents/"*|"$HOME/Downloads/"*)
            fail "macOS blocks background services in Desktop, Documents and Downloads. Move this folder (e.g. to ~/rest) and retry."
            return ;;
    esac
    ensure_python || return
    ensure_firefox || return
    stop_service || { fail "could not stop the old service."; return; }
    write_plist || { fail "invalid service file."; return; }
    if ! start_service; then
        fail "server did not start. Last log lines:"
        tail -n 15 "$LOG_FILE" 2>/dev/null
        return
    fi
    if ! hosts_has_entry; then
        say "Adding rest.home to /etc/hosts (may ask for your password)..."
        printf '\n127.0.0.1 rest.home\n' | sudo tee -a /etc/hosts >/dev/null && flush_dns
    fi
    say "✓ Server installed." "$GREEN"
    [ -f "$DIR/profile.json" ] || launch_setup
    [ -f "$DIR/profile.json" ] || say "Setup not completed: open /setup.html later." "$YELLOW"
    if hosts_has_entry; then say "rest. is at http://$HOST_NAME:$PORT"
    else say "Hosts entry missing. rest. is at http://127.0.0.1:$PORT" "$YELLOW"; fi
}

start_rest() {
    [ -f "$PLIST" ] || { fail "not installed. Use option 1 first."; return; }
    if start_service; then say "✓ Server running." "$GREEN"; else fail "could not start. See $LOG_FILE"; fi
}

stop_rest() {
    is_loaded || { say "Server is not running." "$YELLOW"; return; }
    if stop_service; then say "✓ Server stopped (it starts again at next login)." "$GREEN"; else fail "could not stop the server."; fi
}

status_rest() {
    if [ ! -f "$PLIST" ]; then say "Not installed." "$RED"
    elif is_loaded && port_busy; then say "Running on port $PORT." "$GREEN"
    elif is_loaded; then say "Loaded but not listening. See $LOG_FILE" "$YELLOW"
    else say "Stopped." "$YELLOW"; fi
}

uninstall_rest() {
    stop_service || { fail "could not stop the server."; return; }
    rm -f "$PLIST"
    if grep -qE '^127\.0\.0\.1[[:space:]]+rest\.home[[:space:]]*$' /etc/hosts; then
        sudo sed -i '' -E '/^127\.0\.0\.1[[:space:]]+rest\.home[[:space:]]*$/d' /etc/hosts && flush_dns
    fi
    rm -rf "$PROFILE_DIR" "$VENV_DIR"
    say "✓ Uninstalled." "$GREEN"
}

[ "$(uname)" = "Darwin" ] || { fail "this installer is for macOS."; exit 1; }

while true; do
    clear
    say "======================================\n       REST. - Control Menu\n======================================"
    echo "1) Install rest. (Server + Hosts)"
    echo "2) Start server"
    echo "3) Stop server"
    echo "4) Check server status"
    echo "5) Uninstall everything"
    echo "6) Exit"
    read -r -p "Choose an option [1-6]: " choice || exit 0
    case $choice in
        1) install_rest; pause_menu ;;
        2) start_rest; pause_menu ;;
        3) stop_rest; pause_menu ;;
        4) status_rest; pause_menu ;;
        5) uninstall_rest; pause_menu ;;
        6) exit 0 ;;
        *) say "Invalid option." "$RED"; sleep 1 ;;
    esac
done
