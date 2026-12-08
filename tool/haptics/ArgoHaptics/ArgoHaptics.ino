// Arduino Nano (ATmega328P), 115200 baud. Only Wire from the Arduino core.
// A4 SDA, A5 SCL, common ground. Use a Nano-compatible DRV2605L breakout.
// LRA connects across OUT+ and OUT-. Never connect it to an Arduino pin.
// Zero values keep the motor disabled. Set both register codes from the
// actuator's ratings per TI DRV2605L voltage programming equations before use.
#include <Wire.h>
constexpr uint8_t RATED_VOLTAGE = 0; // 0x16, register value, not millivolts
constexpr uint8_t OD_CLAMP = 0;      // 0x17, closed-loop overdrive limit
constexpr uint8_t DRIVE_TIME = 0x13; // TI reset seed, not a measured frequency
constexpr uint8_t DRV = 0x5A;
bool ready = false;
uint32_t ledUntil = 0, measureAt = 0;
uint8_t parser = 0;
char command = 0;

bool putReg(uint8_t reg, uint8_t value) {
  Wire.beginTransmission(DRV);
  Wire.write(reg);
  Wire.write(value);
  return Wire.endTransmission() == 0;
}

int getReg(uint8_t reg) {
  Wire.beginTransmission(DRV);
  Wire.write(reg);
  if (Wire.endTransmission(false) || Wire.requestFrom(DRV, uint8_t(1)) != 1) return -1;
  return Wire.read();
}

bool calibrate() {
  if (!RATED_VOLTAGE || !OD_CLAMP || DRIVE_TIME > 31) return false;
  Wire.begin();
  Wire.setWireTimeout(10000, true);
  delay(5);
  int status = getReg(0);
  if (status < 0 || (status >> 5) != 7) return false; // DRV2605L
  if (!putReg(0x0C, 0) || !putReg(1, 7) || !putReg(0x1A, 0xA8) ||
      !putReg(0x16, RATED_VOLTAGE) || !putReg(0x17, OD_CLAMP) ||
      !putReg(0x1B, 0x80 | DRIVE_TIME) || !putReg(0x1C, 0xF5) ||
      !putReg(0x1D, 0x80) || !putReg(0x1E, 0x30) || !putReg(0x0C, 1)) return false;
  uint32_t start = millis();
  while (getReg(0x0C) != 0) {
    if (millis() - start > 1800) return false;
    delay(5);
  }
  status = getReg(0);
  return status >= 0 && !(status & 0x0B) && putReg(1, 0) && putReg(3, 6);
}

void play(char code) {
  uint8_t effect;
  switch (code) {
    case 'S': effect = 26; break; // detent
    case 'L': effect =  2; break; // end stop
    case 'T': effect =  5; break; // tap
    case 'Y': effect = 19; break; // switch on
    case 'N': effect =  9; break; // switch off
    case 'P': effect =  8; break; // open / close
    case 'M': effect = 29; break; // media
    case '?': effect = 50; break; // manual resonance probe only
    default: return;
  }
  digitalWrite(LED_BUILTIN, HIGH);
  ledUntil = millis() + (code == 'S' ? 25 : 65);
  measureAt = 0;
  if (!ready) return;
  if (!putReg(0x0C, 0) || !putReg(4, effect) || !putReg(5, 0) || !putReg(0x0C, 1)) {
    putReg(0x0C, 0);
    ready = false;
  } else if (code == '?') {
    measureAt = millis() + 40;
  }
}

void setup() {
  pinMode(LED_BUILTIN, OUTPUT);
  Serial.begin(115200);
  ready = calibrate();
  if (!ready && RATED_VOLTAGE && OD_CLAMP) {
    putReg(0x0C, 0);
    putReg(1, 0x40);
  }
  Serial.println(ready ? F("Argo LRA ready") : F("Argo LED only"));
}

void loop() {
  while (Serial.available()) {
    char c = Serial.read();
    if (c == '@') parser = 1;
    else if (parser == 1) { command = c; parser = 2; }
    else {
      if (parser == 2 && c == '\n') play(command);
      parser = 0;
    }
  }
  if (int32_t(millis() - ledUntil) >= 0) digitalWrite(LED_BUILTIN, LOW);
  if (measureAt && int32_t(millis() - measureAt) >= 0) {
    measureAt = 0;
    int period = getReg(0x22);
    if (period > 0 && getReg(0x0C) == 1) {
      Serial.print(1000000.0 / (98.46 * period), 1);
      Serial.println(F(" Hz"));
    } else Serial.println(F("No active period"));
  }
}
