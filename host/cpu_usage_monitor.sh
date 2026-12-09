#!/bin/bash
# =============================================================================
# Lab3B Laptop Stats Display
# Author: Damian Luciano Muschamp
# Course: ENGR 40M - Spring 2026
#
# Description:
#   This script reads real-time per-core CPU usage from the Linux kernel via
#   /proc/stat and visualizes it on an 8x8 LED matrix driven by an Arduino Uno. Each column of the matrix corresponds to one CPU core (cores 0-7), and the
#   height of the lit LEDs in that column represents the core's current usage
#   percentage. A debounced pushbutton on the Arduino allows the user to
#   start and pause the display without touching the laptop.
#
#   Communication flow:
#     1. Script locates the Arduino over USB and flashes the latest firmware
#     2. A serial handshake syncs bash and Arduino before monitoring begins
#     3. CPU usage is sampled in parallel across all cores using subshells
#     4. LED coordinates are sent over serial (fd 3, write-only)
#     5. Button events are received over serial (fd 4, read-only) by a
#        background listener that writes run state to a temp file
#
# Usage:
#   ./Lab3BBash.sh
#   (Arduino must be connected via USB before running)
# =============================================================================

set -u  # treat unset variables as errors to catch bugs early

# -----------------------------------------------------------------------------
# print_title_card
#   Prints a decorative ASCII art title banner in green to the terminal.
#   Uses a heredoc with a quoted delimiter to safely print backslashes
#   without any shell interpretation.
# -----------------------------------------------------------------------------
print_title_card() {
  printf "\e[32m\n" #green
  cat << 'title'
  ________/\\\___________________________________________________________________________________/\\\\\\____________________/\\\____________/\\\\\\\\\\___/\\\________        
  ________\/\\\__________________________________________________________________________________\////\\\___________________\/\\\__________/\\\///////\\\_\/\\\________       
  ________\/\\\______________________________________/\\\___________________________________________\/\\\___________________\/\\\_________\///______/\\\__\/\\\________      
  ________\/\\\___/\\\\\\\\\_______/\\\\\__/\\\\\___\///___/\\\\\\\\\_____/\\/\\\\\\________________\/\\\_____/\\\\\\\\\____\/\\\________________/\\\//___\/\\\________     
  ___/\\\\\\\\\__\////////\\\____/\\\///\\\\\///\\\__/\\\_\////////\\\___\/\\\////\\\_______________\/\\\____\////////\\\___\/\\\\\\\\\_________\////\\\__\/\\\\\\\\\__    
  __/\\\////\\\____/\\\\\\\\\\__\/\\\_\//\\\__\/\\\_\/\\\___/\\\\\\\\\\__\/\\\__\//\\\______________\/\\\______/\\\\\\\\\\__\/\\\////\\\___________\//\\\_\/\\\////\\\_   
  _\/\\\__\/\\\___/\\\/////\\\__\/\\\__\/\\\__\/\\\_\/\\\__/\\\/////\\\__\/\\\___\/\\\______________\/\\\_____/\\\/////\\\__\/\\\__\/\\\__/\\\______/\\\__\/\\\__\/\\\_  
  _\//\\\\\\\/\\_\//\\\\\\\\/\\_\/\\\__\/\\\__\/\\\_\/\\\_\//\\\\\\\\/\\_\/\\\___\/\\\____________/\\\\\\\\\_\//\\\\\\\\/\\_\/\\\\\\\\\__\///\\\\\\\\\/___\/\\\\\\\\\__ 
  __\//////\//___\////////\//__\///___\///___\///__\///____\////////\//__\///____\///____________\/////////___\////////\//__\/////////_____\/////////_____\/////////___
title
  printf "\e[0m\n\n" #going back to white text
}

# =============================================================================
# GLOBAL CONSTANTS
# All values marked readonly cannot be modified after assignment.
# =============================================================================

# --- Laptop / CPU constants ---
readonly numCores=12                                          # total logical CPU cores on this machine
readonly cpuCores=($(seq -f "cpu%.0f" 0 $(($numCores-1))))   # array of core names: cpu0, cpu1, ... cpu11
readonly samplingRate=.05                                     # seconds between /proc/stat snapshots per core

# --- Kernel stat file ---
readonly cpuUsageStats="/proc/stat"   # Linux kernel file exposing cumulative CPU time counters per core

# --- Arduino constants ---
readonly baudrate=115200        # serial baud rate, must match Arduino sketch
readonly arduinoRebootTime=3    # seconds to wait for Arduino to reboot after flashing
readonly numLEDRow=8            # number of rows (and columns) in the 8x8 LED matrix
readonly LEDPercentGroups=$(((100 / numLEDRow) + 1))   # % of CPU usage each LED row represents (~13%)
readonly finalLEDIndex=$(( numLEDRow - 1 ))            # index of the bottom-most LED row (row 7)

# --- Run state file ---
readonly runStateFile="/tmp/running.txt"   # temp file shared between main loop and buttonListener subshell

# =============================================================================
# GLOBAL VARIABLES
# These are mutable and set at runtime during board/firmware discovery.
# =============================================================================
boardDir=""   # USB device path of the connected Arduino (e.g. /dev/ttyUSB0)
firmDir=""    # path to the selected .ino firmware file

# --- Cleanup trap ---
# Automatically runs on script exit (normal or error):
#   - closes serial write fd 3 and read fd 4
#   - kills all background child processes spawned by this script
#   - removes the temporary run state file
trap 'exec 3>&- 2>/dev/null; exec 4<&- 2>/dev/null; pkill -P $$ 2>/dev/null; rm -f "$runStateFile"' EXIT

# -----------------------------------------------------------------------------
# locate_connected_board
#   Uses arduino-cli to list connected boards and extracts the USB device path.
#   Sets the global $boardDir variable on success.
#   Exits with error code 1 if no board is found.
# -----------------------------------------------------------------------------
locate_connected_board() {
  boardList=$(arduino-cli board list | grep '/dev/tty' | awk '{print $1}')
  if [[ -n "$boardList" ]]; then
    boardDir=$boardList
    printf "\nBoard identified!\nBoard Location: %s\n" "$boardList"
  else
    printf "No board connected.\n"
    exit 1
  fi
}

# -----------------------------------------------------------------------------
# select_firmware
#   Launches fzf (fuzzy finder) to let the user interactively select an .ino
#   firmware file from the current directory tree.
#   Sets the global $firmDir variable on success.
#   Exits with error code 1 if no file is selected.
# -----------------------------------------------------------------------------
select_firmware() {
  printf "Select the Arduino sketch to flash:\n"
  sleep $arduinoRebootTime
  firmDir="$(find . -type f -name "*.ino" | fzf)"

  if [[ -z "$firmDir" ]]; then
    printf "No file selected, exiting...\n"
    exit 1
  else
    printf "$firmDir selected...\n"
  fi
}

# -----------------------------------------------------------------------------
# flash_firmware
#   Compiles and uploads the selected .ino sketch to the Arduino using
#   arduino-cli, bypassing the Arduino IDE entirely.
#   Uses the --clean flag to force a full recompile every time.
#   Exits with error code 1 if compile or upload fails.
# -----------------------------------------------------------------------------
flash_firmware() {
  printf "Recompiling and flashing the firmware to the arduino...\n"
  local ardType=(--fqbn arduino:avr:uno)   # fully qualified board name for Arduino Uno
  arduino-cli compile --clean "${ardType[@]}" "$firmDir" && \
  arduino-cli upload -p "$boardDir" "${ardType[@]}" "$firmDir"

  if [[ $? -eq 0 ]]; then
    printf "\nCompiling and Flashing success!\n"
  else
    printf "\nFlashing failed...Aborting!\n"
    exit 1
  fi
}

# -----------------------------------------------------------------------------
# configure_monitoring
#   Configures the USB serial port and opens two separate file descriptors:
#     fd 3 (write-only) - for sending LED coordinate messages to Arduino
#     fd 4 (read-only)  - for receiving button and handshake messages from Arduino
#   Performs a handshake loop: sends "BASH_READY" and waits for "ARDUINO_READY"
#   before allowing monitoring to begin. This ensures Arduino has fully booted.
# -----------------------------------------------------------------------------
configure_monitoring() {
  stty -F "$boardDir" "$baudrate" raw -echo   # configure serial port: set baud rate, raw mode, no echo
  exec 3> "$boardDir"   # fd 3 write only - for sending LED coordinates to Arduino
  exec 4< "$boardDir"   # fd 4 read only  - for receiving button events from Arduino
  sleep $arduinoRebootTime   # wait for Arduino to finish rebooting after port opens

  while true; do
    echo "BASH_READY" >&3          # signal to Arduino that bash is ready
    read -t 1 -u 4 response        # wait up to 1 second for Arduino's reply on fd 4

    if [[ "$response" == *"ARDUINO_READY"* ]]; then
      printf "Sync successful. Arduino is ready!\n"
      break
    else
      printf "Waiting for Arduino response...\n"
      sleep 1
    fi
  done
}

# -----------------------------------------------------------------------------
# getCoreIdleUsage
#   Extracts the idle time counter for a specific CPU core from a
#   pre-captured snapshot of /proc/stat.
#
#   Arguments:
#     $1 - coreSnapshot : full text content of /proc/stat captured at one moment
#     $2 - coreIdle     : core name to grep for (e.g. "cpu0")
#
#   Output:
#     Prints the idle counter value ($5 in /proc/stat) to stdout.
#
#   /proc/stat field layout (fields $2-$8):
#     user  nice  system  idle  iowait  irq  softirq
# -----------------------------------------------------------------------------
getCoreIdleUsage() {
  local coreSnapshot=$1
  local coreIdle=$2
  echo "$coreSnapshot" | grep "^$coreIdle " | awk '{print $5}'
}

# -----------------------------------------------------------------------------
# getCoreTotalUsage
#   Sums all CPU time counter fields ($2 through $8) for a specific core
#   from a pre-captured snapshot of /proc/stat.
#
#   Arguments:
#     $1 - coreSnapshot : full text content of /proc/stat captured at one moment
#     $2 - coreActive   : core name to grep for (e.g. "cpu0")
#
#   Output:
#     Prints the total of all time fields to stdout.
# -----------------------------------------------------------------------------
getCoreTotalUsage() {
  local coreSnapshot=$1
  local coreActive=$2
  echo "$coreSnapshot" | grep "^$coreActive " | awk '{sum=0; for (i=2; i <= NF; i++) sum+=$i; print sum}'
}

# -----------------------------------------------------------------------------
# getTotalDeltaCoreUsage
#   Calculates real CPU usage percentage for all cores using the delta method:
#     1. Take snapshot 1 of /proc/stat
#     2. Sleep for $samplingRate seconds
#     3. Take snapshot 2 of /proc/stat
#     4. Calculate: usage = (deltaTotal - deltaIdle) / deltaTotal * 100
#
#   All 12 cores are processed in parallel using background subshells (&)
#   to ensure all cores are sampled over the same time window simultaneously.
#   The 'wait' command blocks until all subshells finish before continuing.
#
#   Output:
#     Prints "coreName usagePercent" lines to stdout for each core,
#     which are piped into updateLEDColumn by the main loop.
# -----------------------------------------------------------------------------
getTotalDeltaCoreUsage() {
  for core in "${cpuCores[@]}"; do
  (
    # snapshot 1 - frozen string of /proc/stat at this exact moment
    local snap1=$(cat $cpuUsageStats)
    local idle1=$(getCoreIdleUsage "$snap1" "$core")
    local total1=$(getCoreTotalUsage "$snap1" "$core")

    sleep $samplingRate   # wait between samples so delta reflects real activity

    # snapshot 2 - taken after the sample window
    local snap2=$(cat $cpuUsageStats)
    local idle2=$(getCoreIdleUsage "$snap2" "$core")
    local total2=$(getCoreTotalUsage "$snap2" "$core")

    # delta = what changed during the sample window
    local deltaTotal=$((total2 - total1))
    local deltaIdle=$((idle2 - idle1))

    # guard against division by zero if counters didnt change
    if ((deltaTotal == 0)); then
      echo "${core} 0"
    else
      local usage=$(awk "BEGIN {printf \"%d\", ($deltaTotal - $deltaIdle) / $deltaTotal * 100}")
      echo "${core} ${usage}"
    fi
  ) &   # run each core's calculation in parallel
  done
  wait   # block until all 12 subshells have finished
}

# -----------------------------------------------------------------------------
# clearAllLEDs
#   Sends a "clear" command for every column (0-7) to the Arduino over fd 3.
#   Arduino responds by zeroing out that column in its ledOn[][] array.
#   Called when monitoring is paused to blank the entire display.
# -----------------------------------------------------------------------------
clearAllLEDs() {
  for ((col = 0; col < numLEDRow; col++)); do
    echo "${col} clear" >&3
  done
}

# -----------------------------------------------------------------------------
# updateLEDColumn
#   Converts a core's CPU usage percentage into LED coordinates and sends
#   them to the Arduino over fd 3 (write-only serial).
#
#   LED height calculation:
#     finalLEDOnNum = finalLEDIndex - floor(usage / LEDPercentGroups)
#     LEDs are lit from row 7 (bottom) up to finalLEDOnNum.
#     At 0% usage: no LEDs lit. At 100% usage: all 8 LEDs lit.
#
#   Arguments:
#     $1 - core  : core name (e.g. "cpu3")
#     $2 - usage : integer CPU usage percentage (0-100)
#
#   Cores 8-11 are skipped since the matrix only has 8 columns (0-7).
#   Cores at 0% usage are skipped to avoid unnecessary serial traffic.
# -----------------------------------------------------------------------------
updateLEDColumn() {
  local core=$1
  local coreIndex=${core#cpu}   # strip "cpu" prefix to get the column index number
  local usage=$2

  if (( coreIndex > 7 )); then return; fi   # matrix only has columns 0-7
  if (( usage == 0 )); then return; fi       # nothing to light, skip

  local finalLEDOnNum=$(( finalLEDIndex - (usage / LEDPercentGroups) ))

  echo "${coreIndex} clear" >&3   # clear column before writing new values
  sleep 0.01                       # give Arduino time to process the clear before new LEDs arrive
  for ((i = finalLEDIndex; i >= finalLEDOnNum; i--)); do
    echo "${coreIndex} ${i}" >&3   # send each LED coordinate as "col row"
    sleep $samplingRate             # small gap between messages to prevent Arduino serial buffer overflow
  done
}

# -----------------------------------------------------------------------------
# buttonListener
#   Background process that exclusively reads from fd 4 (Arduino serial input).
#   Watches for "BUTTON_TOGGLE" messages sent by the debounced pushbutton.
#   On each toggle, writes "true" or "false" to $runStateFile so the main
#   loop can check it without ever reading from serial itself.
#
#   Runs as a background subshell (&) so the main loop is never blocked.
#   Uses -t 0.1 timeout on read to avoid permanently holding fd 4.
# -----------------------------------------------------------------------------
buttonListener() {
  while true; do
    if read -t 0.1 -u 4 message 2>/dev/null; then
      if [[ "$message" == *"BUTTON_TOGGLE"* ]]; then
        if [[ "$(cat $runStateFile)" == "true" ]]; then
          echo "false" > "$runStateFile"
          printf "Monitoring paused. Press button to resume.\n"
        else
          echo "true" > "$runStateFile"
          printf "Monitoring resumed.\n"
        fi
      fi
    fi
  done
}

# =============================================================================
# MAIN
# Execution entry point. Runs setup sequence then enters the monitoring loop.
# =============================================================================
clear
print_title_card

printf "Connecting..."
locate_connected_board
echo ""
sleep $arduinoRebootTime
select_firmware
echo ""
flash_firmware
echo ""
configure_monitoring

# block until user presses button to start - Arduino must send BUTTON_TOGGLE
printf "Press button to start monitoring...\n"
while true; do
  if read -t 0.1 -u 4 message 2>/dev/null; then
    if [[ "$message" == *"BUTTON_TOGGLE"* ]]; then
      break
    fi
  fi
done

printf "Monitoring started!\n"

# initialize run state file to "true" (running) and launch button listener
echo "true" > "$runStateFile"
buttonListener &   # runs in background, never blocks main loop

# main monitoring loop
# fd 3 is write-only here - main loop never reads from serial
# run state is checked via file written by buttonListener background process
while true; do
  if [[ "$(cat $runStateFile)" == "true" ]]; then
    # sample all cores in parallel, pipe results into LED updater
    getTotalDeltaCoreUsage | while read core usage; do
      updateLEDColumn "$core" "$usage"
    done
  else
    clearAllLEDs   # blank display while paused
    sleep 0.1      # avoid busy-waiting while paused
  fi
  sleep $samplingRate
done
