/**
 * Lab3B Laptop Stats Display - Arduino Firmware
 * Author: Damian Luciano Muschamp
 * Course: ENGR 40M - Spring 2026
 *
 * Description:
 *   This sketch drives an 8x8 LED matrix to display real-time CPU usage data
 *   received from a bash script running on the host laptop over USB serial.
 *   Each column of the matrix corresponds to one CPU core (cores 0-7), and
 *   the height of lit LEDs in that column represents that core's usage %.
 *
 *   The matrix uses multiplexing to display all LEDs simultaneously:
 *   only one anode (row) wire is activated at a time, cycling through all 8
 *   rows faster than the human eye can detect (~175 microseconds per row).
 *   This means display() must be called continuously in loop() to keep
 *   LEDs visibly lit.
 *
 *   Serial protocol (received from bash, format: "col row\n"):
 *     "BASH_READY"   - handshake signal, Arduino replies "ARDUINO_READY"
 *     "col clear"    - zero out all LEDs in the specified column
 *     "col row"      - turn on the LED at (row, col) in the ledOn matrix
 *
 *   Button behavior:
 *     A debounced pushbutton on A5 sends "BUTTON_TOGGLE" over serial to bash
 *     when pressed. Bash uses this to start/pause monitoring. The debounce
 *     logic uses a 50ms stability window to filter out electrical noise.
 *
 * Serial Monitor setup:
 *   - Line ending: Newline
 *   - Baud rate: 115200
 *
 */

// =============================================================================
// PIN CONFIGURATION
// =============================================================================

const byte numLightsRow = 8;  // grid dimensions - always an 8x8 matrix

const int delayTime = 175;    // microseconds each anode row stays active during multiplexing
                               // too low = dim LEDs, too high = visible flicker

// Anode (+) pins control which ROW is active during multiplexing
// Mapped top-to-bottom: row 0 = pin 13, row 7 = pin 6
const byte ANODE_PINS[numLightsRow] = {13, 12, 11, 10, 9, 8, 7, 6};

// Cathode (-) pins control which COLUMN is lit within the active row
// Mapped left-to-right: col 0 = A3, col 7 = pin 2
const byte CATHODE_PINS[numLightsRow] = {A3, A2, A1, A0, 5, 4, 3, 2};

// Button input pin - uses INPUT_PULLUP so unpressed = HIGH, pressed = LOW
// A5 is an analog pin but digitalRead() works correctly on it for button input
const byte BUTTON_INPUT_PIN = A5;

// Debounce delay in milliseconds - signal must be stable for this long
// before a button press is accepted as valid
const unsigned long debounceDelay = 50;

// =============================================================================
// setup()
//   Runs once on power-on or reset. Initializes serial communication and
//   configures all LED matrix pins as outputs, setting them HIGH (off) initially.
//   Also configures the button pin with internal pullup resistor.
// =============================================================================
void setup() {
  Serial.begin(115200);    // must match $baudrate in bash script
  Serial.setTimeout(10);   // shorten serial read timeout to 10ms so readStringUntil()
                            // does not block long enough to starve the display() call

  // configure all anode and cathode pins as outputs
  for (byte i = 0; i < numLightsRow; i++) {
    pinMode(ANODE_PINS[i], OUTPUT);
    pinMode(CATHODE_PINS[i], OUTPUT);
  }

  // set all pins HIGH to ensure all LEDs start in the OFF state
  // anodes HIGH = row deactivated, cathodes HIGH = column deactivated
  for (byte i = 0; i < numLightsRow; i++) {
    digitalWrite(ANODE_PINS[i], HIGH);
    digitalWrite(CATHODE_PINS[i], HIGH);
  }

  // INPUT_PULLUP enables the internal pullup resistor on A5
  // this means the pin reads HIGH when button is open, LOW when pressed
  pinMode(BUTTON_INPUT_PIN, INPUT_PULLUP);
}

/**
 * display()
 *   Runs one full multiplexing cycle through all 8 rows of the LED matrix.
 *   For each row, activates the appropriate cathode (column) pins based on
 *   the ledOn[][] pattern, then briefly pulses the anode (row) pin LOW to
 *   light those LEDs. When this function returns, all LEDs are off again.
 *
 *   Must be called continuously in loop() - persistence of vision makes the
 *   LEDs appear permanently lit even though each row is only on for 175us.
 *
 *   @param pattern  8x8 array where pattern[row][col] == 1 means LED is on
 *                   Indexed as pattern[anode_row][cathode_col]
 */
void display(byte pattern[8][8]) {
  for (int i = 0; i < numLightsRow; i++) {
    // set cathode pins for this row based on the pattern
    for (int j = 0; j < numLightsRow; j++) {
      if (pattern[i][j] == 1) {
        digitalWrite(CATHODE_PINS[j], LOW);   // LOW activates cathode (current flows, LED on)
      } else {
        digitalWrite(CATHODE_PINS[j], HIGH);  // HIGH deactivates cathode (LED off)
      }
    }
    // briefly activate this row's anode to light the selected LEDs
    digitalWrite(ANODE_PINS[i], LOW);          // LOW activates anode (current flows)
    delayMicroseconds(delayTime);              // hold for visibility without flicker
    digitalWrite(ANODE_PINS[i], HIGH);         // HIGH deactivates anode, all LEDs off again
  }
}

// =============================================================================
// loop()
//   Main execution loop, runs repeatedly as fast as possible.
//   Handles three responsibilities each iteration:
//     1. Parse incoming serial messages from bash and update ledOn[][]
//     2. Call display() to keep the LED matrix visibly lit via multiplexing
//     3. Read and debounce the button, sending BUTTON_TOGGLE to bash if pressed
//
//   'static' variables inside loop() retain their values between calls,
//   acting like persistent state without being globally scoped.
// =============================================================================
void loop() {
  static byte ledOn[8][8];   // persistent LED state matrix, survives between loop() calls
                              // ledOn[row][col] = 1 means that LED should be on
  byte x = 0;
  byte y = 0;

  // --- Serial message handling ---
  // readStringUntil() blocks until newline or timeout (10ms from Serial.setTimeout)
  // short timeout ensures display() is not starved of calls for too long
  if (Serial.available()) {
    String message = Serial.readStringUntil('\n');

    if (message.indexOf("BASH_READY") >= 0) {
      // handshake: bash signals it is ready, Arduino confirms it is also ready
      Serial.println("ARDUINO_READY");

    } else if (message.indexOf("clear") >= 0) {
      // clear command: zero out an entire column before writing new LED values
      // format: "col clear"
      int col = message.toInt();   // toInt() reads up to the first non-numeric char (the space)
      for (int row = 0; row < 8; row++) {
        ledOn[row][col] = 0;
      }

    } else {
      // LED coordinate command: turn on a specific LED
      // format: "col row" (e.g. "3 5" = column 3, row 5)
      int x = message.toInt();                                          // column index (stops at space)
      int y = message.substring(message.indexOf(' ') + 1).toInt();     // row index (after space)

      // bounds check - silently ignore invalid coordinates
      // return exits this loop() iteration but display() will still run next iteration
      if (x < 0 || x > 7 || y < 0 || y > 7) {
        return;
      }
      ledOn[y][x] = 1;   // set LED on at this position (note: y=row, x=col)
    }
  }

  // --- Display refresh ---
  // called every loop() iteration to maintain visible LED state via multiplexing
  display(ledOn);

  // --- Button debouncing ---
  // Uses time-based debouncing: the signal must be stable for debounceDelay ms
  // before the new state is accepted. This filters out electrical bounce noise
  // that occurs immediately after a button press or release.
  //
  // static variables persist between loop() calls to track button history
  static unsigned long lastDebounceTime = 0;   // timestamp of last signal change
  static byte buttonState = HIGH;              // last accepted (stable) button state
  static byte lastButtonState = HIGH;          // raw reading from previous iteration

  // digitalRead works correctly on analog pin A5 for digital HIGH/LOW button input
  // Note: Serial.println(reading) was tested here but caused handshake to get stuck
  int reading = digitalRead(BUTTON_INPUT_PIN);

  // if the raw reading changed from last time, reset the debounce timer
  // this means any bounce resets the clock - we only accept state after full stability
  if (reading != lastButtonState) {
    lastDebounceTime = millis();   // millis() returns ms since boot as unsigned long
                                    // unsigned long prevents overflow issues (holds ~49 days)
  }

  // only accept the new state if signal has been stable for debounceDelay ms
  if (millis() - lastDebounceTime > debounceDelay) {
    if (reading != buttonState) {   // compare against last accepted state, not last raw reading
      buttonState = reading;
      if (buttonState == LOW) {     // LOW means button is pressed (INPUT_PULLUP inverts logic)
        Serial.println("BUTTON_TOGGLE");   // notify bash to toggle monitoring state
      }
    }
  }

  // update last raw reading for next iteration's comparison
  lastButtonState = reading;
}
