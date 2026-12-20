// Chromium performs the device-rate conversion to this context's 24 kHz rate.
class SurfPCM extends AudioWorkletProcessor {
  constructor() { super(); this.pcm = new Uint8Array(4800); this.view = new DataView(this.pcm.buffer); this.offset = 0; this.power = 0; }
  process(inputs, outputs) {
    const channels = inputs[0];
    if (channels && channels.length) {
      for (let i = 0; i < channels[0].length; i++) {
        let sample = 0; for (const channel of channels) sample += channel[i] || 0;
        sample = Math.max(-1, Math.min(1, sample / channels.length));
        this.view.setInt16(this.offset * 2, Math.round(sample * (sample < 0 ? 32768 : 32767)), true);
        this.power += sample * sample; this.offset++;
        if (this.offset === 2400) {
          this.port.postMessage({pcm:this.pcm, rms:Math.sqrt(this.power / this.offset)}, [this.pcm.buffer]);
          this.pcm = new Uint8Array(4800); this.view = new DataView(this.pcm.buffer); this.offset = 0; this.power = 0;
        }
      }
    }
    // Never play captured sound back into Windows loopback (or the user's speakers).
    for (const output of outputs) for (const channel of output) channel.fill(0);
    return true;
  }
}
registerProcessor('surf-pcm', SurfPCM);
