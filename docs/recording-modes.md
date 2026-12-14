# Recording modes

## Session (default)

Press the gesture mapped to **Record Start** to begin and **Record Stop** to end (double-tap and triple-tap under the default Session mapping). The LED flashes green on start and red on stop, and shows solid yellow while recording (unless the phone is connected and the connected-LED indicator is on, which takes priority).

- Start sets the AAD threshold to `65535` (always-on) so the firmware never suppresses audio while recording; stop returns it to `32769` (Session standby). Both values mark Session mode.
- Stopping emits a `0xFFFFFFFC` session-end marker **and rotates the segment**, so the bin holding that marker is listable on the next sync and the processor can finalize without waiting for a silence timeout. (Without the rotate, the last bin of a Session recording, the one carrying its own stop marker, stays unlistable until something else writes.)
- The app treats the captured span as one recording regardless of Silero VAD output.
- Mute is ignored by the firmware in Session mode. Marker works inside a recording and is swallowed in standby.
- AAD Sensitivity and certain VAD settings are hidden in the UI.
- A single **Record Toggle** action can replace the separate Start/Stop pair. Enable "Single recording button" and both mode mappings are normalized so the picker and the firmware never hold an action that doesn't apply.

## Ambient

The device monitors audio continuously. The LED stays off until audio above the AAD threshold wakes the mic pipeline (yellow = recording, when disconnected). The gesture mapped to Marker drops a white-flash bookmark.

- **AAD is the default:** the app treats every captured frame as speech and splits only on the firmware's activity timestamps. No on-phone model runs.
- **Silero VAD is opt-in.** Enabling it (in Recording Settings) shows a one-time warning that Silero uses more battery and takes longer to process. When on, it segments speech from silence and splits on `vadSplitSeconds` of continuous silence (default 2 min).
- Either way, an optional max-length cap (`vadMaxConversationMinutes`, off by default) can force a split even without silence.
- A **marker also protects audio**: the firmware pins the gate open for 50 s and the app forces the matching window through as speech, so ~60 s from the tap survives regardless of threshold or Silero.
- **Record Start opens a Priority Recording**: the firmware rotates the segment and writes a `0xFFFFFFF8` boundary, the app finalizes the Ambient recording in progress and force-captures (no silence splitting, shown red) until the matching stop or the firmware's safety cap (default 2 h).
- Recordings accumulate across sync cycles. Partial in-progress recordings are re-processed each run.
