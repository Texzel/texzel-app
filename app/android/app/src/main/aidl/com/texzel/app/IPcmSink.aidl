package com.texzel.app;

// Where the shell side of the call capture sends its audio: 16 kHz, one channel, 16 bit little endian. oneway, so the capture thread never waits for the app.
oneway interface IPcmSink {
    void onPcm(in byte[] data);

    // The capture ended. The text is empty after a stop, and a reason in plain words after a failure.
    void onEnd(String error);
}
