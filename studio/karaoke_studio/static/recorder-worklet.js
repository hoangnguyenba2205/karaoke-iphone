// Ghi micro và nhạc đang phát trên cùng một đồng hồ, để máy so được độ trễ của loa.
class Recorder extends AudioWorkletProcessor {
  constructor() {
    super();
    this.size = 4096;
    this.reset();
    this.active = true;
    this.port.onmessage = () => { this.flush(); this.active = false; this.port.postMessage({ done: true }); };
  }
  reset() {
    this.microphone = new Float32Array(this.size);
    this.played = new Float32Array(this.size);
    this.filled = 0;
  }
  flush() {
    if (!this.filled) return;
    this.port.postMessage({
      time: this.time, microphone: this.microphone.subarray(0, this.filled), played: this.played.subarray(0, this.filled),
    });
    this.reset();
  }
  process(inputs) {
    if (!this.active) return false;
    const [microphone, played] = inputs;
    const frames = microphone[0]?.length || played[0]?.length || 128;
    if (!this.filled) this.time = currentTime;
    if (microphone[0]) this.microphone.set(microphone[0], this.filled);
    for (const channel of played) {
      for (let i = 0; i < frames; i++) this.played[this.filled + i] += channel[i] / played.length;
    }
    this.filled += frames;
    if (this.filled + 128 > this.size) this.flush();
    return true;
  }
}
registerProcessor('karaoke-recorder', Recorder);
