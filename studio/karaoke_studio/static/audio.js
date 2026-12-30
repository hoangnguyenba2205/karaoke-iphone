// Phát nhạc với tông tuỳ chỉnh, thu micro và trộn bản thu.
import SignalsmithStretch from './vendor/SignalsmithStretch.mjs';

const RATE = 44100;
let context;
const stored = (name) => { try { return localStorage[name]; } catch { return undefined; } };

export async function audioContext() {
  if (!context) {
    context = new AudioContext({ sampleRate: RATE, latencyHint: 'interactive' });
    await context.audioWorklet.addModule('recorder-worklet.js');
  }
  await context.resume();
  return context;
}

// --- độ trễ của loa: thời gian từ lúc máy phát tới lúc tai (và micro) nghe thấy ---
// Loa Bluetooth có hai chế độ: nghe nhạc, và đàm thoại khi micro của chính nó được mở.
// Mỗi chế độ trễ khác nhau nên phải nhớ riêng.
const readDelay = (name) => {
  const saved = Number(stored(name));
  return stored(name) !== undefined && Number.isFinite(saved) ? saved : null;
};
export const speaker = {
  usesOwnMicrophone: false,
  get recording() { return readDelay('recordDelay') ?? this.playing; },
  get playing() { return readDelay('playDelay') ?? (context?.outputLatency || 0.05); },
  set playing(seconds) { localStorage.playDelay = String(seconds); },
  get measured() { return readDelay('recordDelay') !== null; },
  save(seconds) {
    localStorage.recordDelay = String(seconds);
    if (!this.usesOwnMicrophone) this.playing = seconds;
  },
};

export const microphone = {
  get id() { return stored('microphoneId') || ''; },
  set id(value) { localStorage.microphoneId = value; },
  async list() {
    return (await navigator.mediaDevices.enumerateDevices()).filter((d) => d.kind === 'audioinput' && d.deviceId);
  },
  async open() {
    // Tắt các bộ lọc dành cho cuộc gọi vì chúng làm méo giọng hát; app tự lọc nhạc sau khi thu.
    const audio = { echoCancellation: false, noiseSuppression: false, autoGainControl: false };
    if (this.id) audio.deviceId = { ideal: this.id };
    try {
      const stream = await navigator.mediaDevices.getUserMedia({ audio });
      const label = stream.getAudioTracks()[0]?.label || '';
      speaker.usesOwnMicrophone = /hands-?free|bluetooth|headset|ag audio/i.test(label);
      // Loa Bluetooth cần chút thời gian để chuyển sang chế độ đàm thoại.
      await new Promise((resolve) => setTimeout(resolve, speaker.usesOwnMicrophone ? 2000 : 200));
      return stream;
    } catch (error) {
      throw new Error(error.name === 'NotFoundError'
        ? 'Không thấy micro nào. Cắm micro rồi thử lại.'
        : 'Chưa dùng được micro. Vào Cài đặt Windows, Quyền riêng tư, Micro và cho phép ứng dụng dùng micro.');
    }
  },
};

class Capture {
  constructor(ctx, stream, playedNode) {
    this.stream = stream;
    this.playedNode = playedNode;
    this.chunks = [];
    this.level = 0;
    this.node = new AudioWorkletNode(ctx, 'karaoke-recorder', { numberOfInputs: 2, numberOfOutputs: 0 });
    this.source = ctx.createMediaStreamSource(stream);
    this.source.connect(this.node, 0, 0);
    playedNode.connect(this.node, 0, 1);
    this.finished = new Promise((resolve) => {
      this.node.port.onmessage = ({ data }) => {
        if (data.done) return resolve();
        this.chunks.push(data);
        this.level = data.microphone.reduce((top, v) => Math.max(top, Math.abs(v)), 0);
      };
    });
  }
  async stop() {
    this.node.port.postMessage('stop');
    await this.finished;
    this.close();
    return this.chunks;
  }
  close() {
    this.playedNode.disconnect(this.node);
    this.source.disconnect();
    this.stream.getTracks().forEach((track) => track.stop());
  }
}

export function encodeWav(channels, rate = RATE) {
  const frames = channels[0].length, count = channels.length;
  const view = new DataView(new ArrayBuffer(44 + frames * count * 2));
  const text = (at, value) => [...value].forEach((c, i) => view.setUint8(at + i, c.charCodeAt(0)));
  text(0, 'RIFF'); view.setUint32(4, 36 + frames * count * 2, true); text(8, 'WAVEfmt ');
  view.setUint32(16, 16, true); view.setUint16(20, 1, true); view.setUint16(22, count, true);
  view.setUint32(24, rate, true); view.setUint32(28, rate * count * 2, true);
  view.setUint16(32, count * 2, true); view.setUint16(34, 16, true);
  text(36, 'data'); view.setUint32(40, frames * count * 2, true);
  const out = new Int16Array(view.buffer, 44);
  channels.forEach((samples, c) => {
    for (let i = 0; i < frames; i++) out[i * count + c] = Math.max(-1, Math.min(1, samples[i])) * 32767;
  });
  return new Blob([view.buffer], { type: 'audio/wav' });
}

function joinCapture(chunks) {
  const length = chunks.reduce((sum, c) => sum + c.microphone.length, 0);
  const channels = [new Float32Array(length), new Float32Array(length)];
  let at = 0;
  for (const chunk of chunks) {
    channels[0].set(chunk.microphone, at);
    channels[1].set(chunk.played, at);
    at += chunk.microphone.length;
  }
  return encodeWav(channels);
}

export class SongPlayer {
  static async open(music, guide) {
    const ctx = await audioContext();
    const player = new SongPlayer();
    [player.music, player.guide] = await Promise.all([ctx.decodeAudioData(music), ctx.decodeAudioData(guide)]);
    player.stretch = await SignalsmithStretch(ctx);
    player.stretch.connect(ctx.destination);
    player.latency = await player.stretch.latency();
    player.guideGain = ctx.createGain();
    player.guideGain.connect(player.stretch);
    Object.assign(player, { ctx, offset: 0, state: 'idle', semitones: 0, sources: [], onEnd: () => {} });
    player.guideVolume = 0;
    return player;
  }

  get duration() { return this.music.duration; }
  get delay() { return this.capture ? speaker.recording : speaker.playing; }
  get level() { return this.capture?.level || 0; }
  set guideVolume(value) { this.guideGain.gain.value = value; }
  set key(semitones) {
    this.semitones = semitones;
    this.stretch.schedule({ active: true, semitones });
  }

  // Vị trí trong bài mà người hát đang nghe thấy.
  get time() {
    if (this.state !== 'playing') return this.offset;
    const now = this.offset + this.ctx.currentTime - this.startedAt - this.latency - this.delay;
    return Math.max(this.offset, Math.min(this.duration, now));
  }

  play() {
    this.key = this.semitones;
    this.startedAt = this.ctx.currentTime + 0.12;
    this.sources = [[this.music, this.stretch], [this.guide, this.guideGain]].map(([buffer, target]) => {
      const source = new AudioBufferSourceNode(this.ctx, { buffer });
      source.connect(target);
      source.start(this.startedAt, this.offset);
      return source;
    });
    this.sources[0].onended = () => {
      // Phần cuối còn nằm trong bộ chỉnh tông và loa.
      this.ending = setTimeout(() => { this.pause(); this.offset = 0; this.state = 'idle'; this.onEnd(); },
        (this.latency + this.delay) * 1000);
    };
    this.state = 'playing';
  }

  pause() {
    if (this.state !== 'playing') return;
    const position = this.time;
    clearTimeout(this.ending);
    for (const source of this.sources) { source.onended = null; source.stop(); source.disconnect(); }
    this.offset = position;
    this.state = 'paused';
  }

  seek(target) {
    const resume = this.state === 'playing';
    this.pause();
    this.offset = Math.max(0, Math.min(this.duration - 0.5, target));
    if (resume) this.play();
  }

  stop() { this.pause(); this.offset = 0; this.state = 'idle'; }

  // Micro chỉ mở khi thu, để lúc hát thường loa Bluetooth vẫn phát nhạc chất lượng đầy đủ.
  async record() {
    this.stop();
    const stream = await microphone.open();
    this.capture = new Capture(this.ctx, stream, this.stretch);
    this.play();
  }

  /** Dừng thu. Trả về file hai kênh và vị trí trong bài của mẫu đầu tiên. */
  async finishRecording() {
    const capture = this.capture;
    this.capture = null;
    const chunks = await capture.stop();
    const start = chunks.length ? chunks[0].time - this.startedAt - this.latency : 0;
    const seconds = chunks.reduce((sum, c) => sum + c.microphone.length, 0) / RATE;
    this.stop();
    return { file: joinCapture(chunks), start, seconds };
  }

  cancelRecording() { this.capture?.close(); this.capture = null; this.stop(); }

  close() {
    this.cancelRecording();
    this.guideGain.disconnect();
    this.stretch.disconnect();
    this.stretch.stop();
  }
}

/** Phát vài tiếng xoẹt ngắn và thu lại, để máy chủ đo độ trễ. */
export async function recordTestSound() {
  const ctx = await audioContext();
  const stream = await microphone.open();
  const buffer = ctx.createBuffer(1, RATE * 4, RATE), data = buffer.getChannelData(0);
  [0.5, 1.3, 2.0, 2.9].forEach((at) => {
    for (let i = 0; i < RATE * 0.25; i++) {
      const t = i / RATE;
      data[Math.floor(at * RATE) + i] = 0.5 * Math.sin(Math.PI * i / (RATE * 0.25)) * Math.sin(2 * Math.PI * (400 * t + 9000 * t * t));
    }
  });
  const source = new AudioBufferSourceNode(ctx, { buffer });
  const capture = new Capture(ctx, stream, source);
  source.connect(ctx.destination);
  const ended = new Promise((resolve) => { source.onended = resolve; });
  source.start();
  await ended;
  await new Promise((resolve) => setTimeout(resolve, 1000));
  return joinCapture(await capture.stop());
}

// --- nghe lại và xuất bản thu ---
function hall(ctx) {
  const buffer = ctx.createBuffer(2, RATE * 1.8, RATE);
  for (let c = 0; c < 2; c++) {
    const data = buffer.getChannelData(c);
    for (let i = 0; i < data.length; i++) data[i] = (Math.random() * 2 - 1) * Math.exp(-i / RATE * 3.2);
  }
  return buffer;
}

async function mixGraph(ctx, key) {
  const stretch = await SignalsmithStretch(ctx);
  const nodes = {
    stretch, music: ctx.createGain(), voice: ctx.createGain(), wet: ctx.createGain(), out: ctx.createDynamicsCompressor(),
    latency: await stretch.latency(),
  };
  const reverb = new ConvolverNode(ctx, { buffer: hall(ctx) });
  nodes.music.connect(stretch).connect(nodes.out);
  nodes.voice.connect(nodes.out);
  nodes.voice.connect(reverb).connect(nodes.wet).connect(nodes.out);
  // Chặn đỉnh để giọng to không làm vỡ tiếng.
  nodes.out.threshold.value = -3; nodes.out.ratio.value = 12; nodes.out.knee.value = 3;
  nodes.out.connect(ctx.destination);
  await stretch.schedule({ active: true, semitones: key });
  return nodes;
}

function applyMix(nodes, mix) {
  nodes.music.gain.value = mix.music;
  nodes.voice.gain.value = mix.voice * 2;
  nodes.wet.gain.value = mix.reverb * 0.8;
}

function startMix(ctx, nodes, mixer, when, origin) {
  const music = new AudioBufferSourceNode(ctx, { buffer: mixer.music });
  music.connect(nodes.music);
  music.start(when, origin);
  const voice = new AudioBufferSourceNode(ctx, { buffer: mixer.voice });
  voice.connect(nodes.voice);
  // Nhạc ra trễ vì đi qua bộ chỉnh tông, nên giọng cũng lùi lại đúng bằng đó.
  const start = mixer.take.segments[0].songStart + mixer.mix.voiceOffset - origin;
  voice.start(when + nodes.latency + Math.max(0, start), Math.max(0, -start));
  return [music, voice];
}

export class TakeMixer {
  static async open(take, music, voice) {
    const ctx = await audioContext();
    const mixer = new TakeMixer();
    [mixer.music, mixer.voice] = await Promise.all([ctx.decodeAudioData(music), ctx.decodeAudioData(voice)]);
    Object.assign(mixer, { ctx, take, mix: { ...take.mix }, offset: 0, playing: false, sources: [] });
    mixer.nodes = await mixGraph(ctx, take.key);
    applyMix(mixer.nodes, mixer.mix);
    return mixer;
  }
  get duration() {
    return Math.min(this.music.duration, this.take.segments[0].songStart + this.voice.duration + 1.5);
  }
  get time() {
    if (!this.playing) return this.offset;
    return Math.max(this.offset, Math.min(this.duration, this.offset + this.ctx.currentTime - this.startedAt - this.nodes.latency));
  }
  set(name, value) {
    this.mix[name] = value;
    applyMix(this.nodes, this.mix);
    if (name === 'voiceOffset' && this.playing) { this.pause(); this.play(); }
  }
  async replaceVoice(data) {
    const resume = this.playing;
    this.pause();
    this.voice = await this.ctx.decodeAudioData(data);
    if (resume) this.play();
  }
  play() {
    if (this.offset >= this.duration - 0.2) this.offset = 0;
    this.startedAt = this.ctx.currentTime + 0.1;
    this.sources = startMix(this.ctx, this.nodes, this, this.startedAt, this.offset);
    this.playing = true;
  }
  pause() {
    if (!this.playing) return;
    this.offset = this.time;
    this.playing = false;
    for (const source of this.sources) { source.stop(); source.disconnect(); }
  }
  seek(target) {
    const resume = this.playing;
    this.pause();
    this.offset = Math.max(0, Math.min(this.duration, target));
    if (resume) this.play();
  }
  async export() {
    const lead = this.nodes.latency;
    const ctx = new OfflineAudioContext(2, Math.ceil((this.duration + lead) * RATE), RATE);
    const nodes = await mixGraph(ctx, this.take.key);
    applyMix(nodes, this.mix);
    startMix(ctx, nodes, this, 0, 0);
    const rendered = await ctx.startRendering();
    const skip = Math.round(nodes.latency * RATE);
    return encodeWav([0, 1].map((c) => rendered.getChannelData(c).subarray(skip)));
  }
  close() {
    this.pause();
    this.nodes.out.disconnect();
    this.nodes.stretch.stop();
  }
}
