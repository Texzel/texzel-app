package com.texzel.app;

import com.texzel.app.IPcmSink;

// The user service that Shizuku starts as the shell user. UNVERIFIED on a real phone: see docs/capture-source.md.
interface ICallCaptureService {
    // The number Shizuku reserves for the call that ends the service.
    void destroy() = 16777114;

    // kind 0: the far side of a call (the playback of voice communication, through an audio policy mix).
    // kind 1: the owner's own voice (a voice communication microphone capture).
    // Returns an empty text when it started, and a reason in plain words when it did not.
    String start(int kind, IPcmSink sink) = 1;

    void stop(int kind) = 2;
}
