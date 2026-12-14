# LED state machine

Priority order (highest wins):

| Priority | Condition | LED |
|----------|-----------|-----|
| 1 | Device off | Off |
| 2 | Fatal SD fault | Blinking Red (~500 ms). Overrides stealth / mute / flash / charging; the blink distinguishes it from solid-red mute |
| 3 | Flash event | ~1 s flash, overrides stealth. White = marker; Green = recording start; Red = recording stop |
| 4 | Stealth (LED gate off, not charging) | Off |
| 5 | Muted | Solid Red |
| 6 | Low battery (< 10%) | Solid Purple |
| 7 | BLE connected **and** the connected-LED indicator is enabled | Solid Blue (wins over recording state) |
| 8 | Session recording active (AAD threshold = 65535) | Solid Yellow |
| 9 | AAD Ambient recording (`aad_is_recording()`) | Solid Yellow |
| 10 | Idle, or Session standby | Off |

**Charging overlay** (applied on top of base state):
- Fully charged (>= 98%): Solid Green
- Charging: 500 ms blink between Green and current base color

Charging **bypasses the stealth gate at display time** rather than turning the gate on, so the charge indicator shows in stealth without mutating the stored state and unplugging can't drop a live mute indicator. Muting does force the gate on, so a mute tap always gives feedback from the default-off state; Toggle LED can still turn it back off mid-mute.

**Button actions** that drive these LED states (marker flash, record start/stop, mute, LED toggle) are user-configurable. See [Button mapping](button-mapping.md) for the gesture map, available actions, and reserved gestures.
