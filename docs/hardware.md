# Supported hardware

- **Omi wearable (Omi Consumer, nRF5340) running compatible Texzel firmware.**
- **Omi DK2 (DIY: XIAO nRF52840 Sense + Adafruit Audio BFF).** Build, flash and
  differences are in the firmware repository, <https://github.com/Texzel/texzel-fw>.

Texzel replaces the device's firmware; the stock Omi firmware is not compatible with
the Texzel app. The firmware (<https://github.com/Texzel/texzel-fw>) targets the Omi boards and is flashed over BLE from the app (Device Settings →
Firmware) or by J-Link for recovery (get the images from [Based Hardware's releases](https://github.com/BasedHardware/omi/releases); they are not stored here).

| Component | Part | Spec |
|-----------|------|------|
| SoC | nRF5340-CLAA | Dual-core Bluetooth LE |
| Wi-Fi | nRF7002-CEAA-R7 | Wi-Fi 6 (present on the board; unused by this firmware) |
| Microphones | MMICT5838-00-012 x2 | TDK top-port PDM |
| NAND Flash | CSNP4GCR01-DPW | 512 MB |
| IMU | LSM6DS3TR-C | 6-axis accel/gyro. The gyro is off and the accelerometer runs in low-power mode, nothing reads the motion data; the accelerometer stays on only because the chip stops its clock counter if both halves idle, and that counter is what bridges a restart |
| Battery | GRP1654M1-1C-1S1P | 3.7 V 150 mAh LiPo |
| Charger | BQ25101YFPR | Li-Ion, magnetic pogo pins |
| Motor | not listed | 3 V vibration, D5.0×H2.5 mm |

PCB: mainboard (v1.2) + charger board (v1.0) + FPC (v1.0). The hardware design files are Based Hardware's, under their own MIT license: <https://github.com/BasedHardware/omi>.

The app talks to the device through a device adapter (`OmiDeviceAdapter`), so
Omi-specific protocol details stay out of the recording pipeline; another capture device
would be a second adapter. Only the Omi
adapter exists today, and the app manages one paired device at a time.
