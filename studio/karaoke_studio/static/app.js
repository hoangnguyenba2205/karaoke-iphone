import { SongPlayer, TakeMixer, microphone, recordTestSound, speaker } from './audio.js';

const token = location.hash.slice(1) || sessionStorage.token || '';
sessionStorage.token = token;
const $ = (id) => document.getElementById(id);
const main = $('main');
const state = { songs: [], jobs: [], current: null, app: null };
let leave = () => {};

// --- tiện ích ---
function el(tag, props = {}, ...children) {
  const node = document.createElement(tag);
  for (const [name, value] of Object.entries(props)) {
    if (name.startsWith('on')) node.addEventListener(name.slice(2), value);
    else if (name in node) node[name] = value;
    else node.setAttribute(name, value);
  }
  node.append(...children.filter((c) => c !== null && c !== undefined && c !== false));
  return node;
}

async function request(path, { json, ...options } = {}) {
  const headers = { Authorization: `Bearer ${token}` };
  if (json !== undefined) { headers['Content-Type'] = 'application/json'; options.body = JSON.stringify(json); }
  let response;
  try { response = await fetch(`/api/${path}`, { ...options, headers }); }
  catch { throw new Error('Karaoke Studio đã dừng. Hãy mở lại app.'); }
  if (!response.ok) {
    const body = await response.json().catch(() => ({}));
    throw new Error(typeof body.detail === 'string' ? body.detail : `Có lỗi khi xử lý (mã ${response.status}).`);
  }
  return response;
}
const api = async (path, options) => {
  const response = await request(path, options);
  return response.status === 204 ? null : response.json();
};
const bytes = async (path) => (await request(path)).arrayBuffer();

let toastTimer;
function toast(text) {
  $('toast').textContent = text;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => { $('toast').textContent = ''; }, 6000);
}
const guarded = (action) => async (event) => {
  event?.preventDefault?.();
  try { await action(event); } catch (error) { toast(error.message); }
};
const clock = (s) => `${Math.floor(s / 60)}:${String(Math.floor(s % 60)).padStart(2, '0')}`;
const keyName = (k) => (k === 0 ? 'Gốc' : k > 0 ? `+${k}` : `−${-k}`);
const signed = (v) => `${v >= 0 ? '+' : '−'}${Math.abs(v).toFixed(2)} giây`;
const percent = (v) => `${Math.round(v * 100)}%`;

function slider(label, value, { min = 0, max = 1, step = 0.01, format = percent, change }) {
  const shown = el('span', { textContent: format(value) });
  const input = el('input', { type: 'range', min, max, step, value });
  input.addEventListener('input', () => { shown.textContent = format(+input.value); change(+input.value); });
  return el('label', {}, el('span', { className: 'row' }, el('span', { className: 'grow', textContent: label }), shown), input);
}

function show(...nodes) {
  leave();
  leave = () => {};
  main.replaceChildren(...nodes);
  main.scrollTop = 0;
}

// --- danh sách bên trái ---
const stages = {
  queued: 'Đang chờ', download: 'Đang tải nhạc', separate: 'Đang tách giọng', lyrics: 'Đang khớp lời', package: 'Đang đóng gói',
};

function drawSongs() {
  const query = $('search').value.trim().toLocaleLowerCase('vi');
  const found = state.songs.filter((s) => `${s.title} ${s.artist}`.toLocaleLowerCase('vi').includes(query));
  $('songs').replaceChildren(...found.map((song) => el('button', {
    className: 'song', onclick: guarded(() => openSong(song.id)), 'aria-current': String(song.id === state.current),
  }, el('b', { textContent: song.title }), el('span', { textContent: song.artist || 'Chưa rõ ca sĩ' }))));
  if (!found.length) {
    $('songs').append(el('p', { className: 'dim', textContent: query ? 'Không có bài nào khớp.' : 'Chưa có bài nào.' }));
  }
}

function drawJobs() {
  $('jobs').replaceChildren(...state.jobs.filter((j) => j.status !== 'done').map((job) => el('li', { className: 'card' },
    el('b', { textContent: job.label }),
    job.status === 'failed'
      ? el('p', { className: 'bad', textContent: job.error })
      : el('progress', { value: job.progress, 'aria-label': 'Tiến độ' }),
    job.status === 'failed'
      ? el('button', { textContent: 'Đóng', onclick: guarded(async () => { await api(`jobs/${job.id}`, { method: 'DELETE' }); await refresh(); }) })
      : el('p', { className: 'dim', textContent: stages[job.stage] || '' }))));
}

function drawSetup() {
  const models = state.app?.models;
  $('setup').hidden = !models || models.status === 'ready';
  if ($('setup').hidden) return;
  const failed = models.status === 'failed';
  $('setup').replaceChildren(
    el('b', { textContent: failed ? 'Chưa tải được bộ xử lý' : 'Đang tải bộ xử lý lần đầu' }),
    failed ? el('p', { className: 'dim', textContent: 'Kiểm tra mạng và dung lượng ổ đĩa.' })
      : el('progress', { value: models.progress, 'aria-label': 'Tiến độ tải' }),
    failed ? el('button', { textContent: 'Tải lại', onclick: guarded(() => api('app/models', { method: 'POST' })) })
      : el('p', { className: 'dim', textContent: `${percent(models.progress)} của 1,4 GB. Bạn có thể thêm bài trước, máy sẽ làm khi tải xong.` }));
}

async function refresh() {
  const [songs, jobs, app] = await Promise.all([api('songs'), api('jobs'), api('app')]);
  const changed = JSON.stringify(songs) !== JSON.stringify(state.songs);
  Object.assign(state, { songs, jobs, app });
  if (changed) drawSongs();
  drawJobs();
  drawSetup();
}

// --- tạo bài ---
function openCreate() {
  state.current = null;
  drawSongs();
  const url = el('input', { autocomplete: 'off', placeholder: 'https://youtu.be/…' });
  const file = el('input', { type: 'file', accept: 'audio/*,video/mp4,video/webm' });
  const lyrics = el('textarea', { rows: 9 });
  const submit = el('button', { className: 'primary', textContent: 'Tạo bản karaoke' });
  const form = el('form', { className: 'page', onsubmit: guarded(async () => {
    if (!file.files[0] && !url.value.trim()) throw new Error('Hãy dán link YouTube hoặc chọn một file nhạc.');
    submit.disabled = true;
    try {
      if (file.files[0]) {
        const body = new FormData();
        body.append('file', file.files[0]);
        body.append('lyrics', lyrics.value);
        await api('jobs/upload', { method: 'POST', body });
      } else {
        await api('jobs', { method: 'POST', json: { url: url.value, lyrics: lyrics.value } });
      }
      form.reset();
      await refresh();
      toast('Đã thêm vào hàng đợi. Tiến độ hiện ở cột bên trái.');
    } finally { submit.disabled = false; }
  }) },
  el('h1', { textContent: 'Tạo bài mới' }),
  el('label', {}, el('span', { textContent: 'Link YouTube' }), url,
    el('span', { textContent: 'Nên chọn bản có ca sĩ hát: máy cần nghe giọng để khớp lời từng chữ.' })),
  el('label', {}, el('span', { textContent: 'Hoặc chọn file nhạc' }), file),
  el('label', {}, el('span', { textContent: 'Lời bài hát (để trống thì máy tự tìm)' }), lyrics),
  el('div', {}, submit));
  show(form);
  url.focus();
}

// --- lời chạy ---
function lineAt(lines, time) {
  let index = lines.findLastIndex((line) => line.start <= time);
  if (index < 0) return 0;
  if (index + 1 < lines.length && time > lines[index].end + 0.4) index += 1;
  return index;
}

function countdown(lines, time) {
  const next = lines.findIndex((line) => line.start > time);
  if (next < 0) return 0;
  const rest = next ? lines[next - 1].end : 0, remaining = lines[next].start - time;
  return lines[next].start - rest >= 5 && time >= rest && remaining <= 3 ? Math.ceil(remaining) : 0;
}

function lyricStage(lines) {
  const dots = el('div', { className: 'dots' }, el('i'), el('i'), el('i'));
  const now = el('div', { className: 'now' });
  const next = [el('div', { className: 'next' }), el('div', { className: 'next' })];
  const node = el('div', { className: 'stage' }, dots, now, ...next);
  let shown = -1, words = [];
  return { node, draw(time) {
    if (!lines.length) return;
    const index = lineAt(lines, time);
    if (index !== shown) {
      shown = index;
      words = lines[index].words.map((word) => el('span', { textContent: word.text }));
      now.replaceChildren(...words.flatMap((word) => [word, ' ']));
      next.forEach((row, i) => { row.textContent = lines[index + 1 + i]?.words.map((w) => w.text).join(' ') || ''; });
    }
    lines[index].words.forEach((word, i) => {
      const sung = word.end > word.start ? (time - word.start) / (word.end - word.start) : Number(time >= word.start);
      words[i].style.setProperty('--sung', Math.max(0, Math.min(1, sung)).toFixed(3));
    });
    const left = countdown(lines, time);
    [...dots.children].forEach((dot, i) => dot.classList.toggle('on', i < left));
  } };
}

// --- hát ---
const ICONS = { play: 'M8 5l11 7-11 7z', pause: 'M7 5h4v14H7zM13 5h4v14h-4z' };
function icon(name) {
  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  svg.setAttribute('viewBox', '0 0 24 24'); svg.setAttribute('width', '30'); svg.setAttribute('aria-hidden', 'true');
  const path = document.createElementNS('http://www.w3.org/2000/svg', 'path');
  path.setAttribute('d', ICONS[name]); path.setAttribute('fill', 'currentColor');
  svg.append(path);
  return svg;
}

let opening = 0;
async function openSong(id) {
  const ticket = ++opening;
  state.current = id;
  drawSongs();
  const song = state.songs.find((s) => s.id === id);
  show(el('div', { className: 'page' }, el('p', { className: 'dim', textContent: 'Đang mở bài…' })));
  const base = `songs/${id}`;
  const [lyrics, settings, music, guide] = await Promise.all([
    api(`${base}/files/lyrics.json`), api(`${base}/settings`), bytes(`${base}/files/instrumental.m4a`), bytes(`${base}/files/vocals.m4a`)]);
  const player = await SongPlayer.open(music, guide);
  if (ticket !== opening || state.current !== id) { player.close(); return; }
  player.semitones = settings.key;
  player.guideVolume = settings.guideVolume;

  let saving;
  const save = () => {
    clearTimeout(saving);
    saving = setTimeout(guarded(() => api(`${base}/settings`, { method: 'PUT', json: settings })), 400);
  };
  const stage = lyricStage(lyrics.lines);
  const position = el('input', { type: 'range', min: 0, max: player.duration, step: 0.1, value: 0, 'aria-label': 'Vị trí trong bài' });
  const elapsed = el('span', { textContent: '0:00' });
  const keyValue = el('output', { textContent: keyName(settings.key) });
  const setKey = (change) => {
    if (player.capture) return;
    settings.key = Math.max(-7, Math.min(7, settings.key + change));
    player.key = settings.key;
    keyValue.textContent = keyName(settings.key);
    save();
  };
  const down = el('button', { textContent: '−', 'aria-label': 'Hạ tông', onclick: () => setKey(-1) });
  const up = el('button', { textContent: '+', 'aria-label': 'Nâng tông', onclick: () => setKey(1) });
  const play = el('button', { className: 'primary play', onclick: () => {
    if (player.state === 'playing') player.pause(); else player.play();
    update();
  } });
  const record = el('button', { textContent: 'Hát và thu âm', onclick: guarded(async () => {
    if (player.capture) return finish();
    record.disabled = play.disabled = true;
    record.textContent = 'Đang mở micro…';
    try { await player.record(); } finally { record.disabled = play.disabled = false; update(); }
  }) });
  const meter = el('i');
  const recording = el('div', { className: 'row', hidden: true }, el('span', { className: 'rec', textContent: 'Đang thu' }), el('div', { className: 'meter' }, meter));
  const again = el('button', { textContent: 'Hát lại từ đầu', onclick: guarded(async () => {
    const wasRecording = Boolean(player.capture);
    player.cancelRecording();
    if (wasRecording) await player.record(); else player.play();
    update();
  }) });
  const menu = el('button', { textContent: 'Tuỳ chọn', onclick: () => openOptions(song, settings, save, player) });

  function update() {
    const isRecording = Boolean(player.capture), isPlaying = player.state === 'playing';
    play.hidden = isRecording;
    play.replaceChildren(icon(isPlaying ? 'pause' : 'play'));
    play.setAttribute('aria-label', isPlaying ? 'Tạm dừng' : 'Phát');
    record.textContent = isRecording ? 'Xong' : 'Hát và thu âm';
    record.classList.toggle('primary', isRecording);
    recording.hidden = !isRecording;
    position.disabled = down.disabled = up.disabled = menu.disabled = isRecording;
  }

  async function finish() {
    if (!player.capture) return;
    const { file, start, seconds } = await player.finishRecording();
    update();
    if (seconds < 3) return toast('Bản thu quá ngắn nên không lưu.');
    show(el('div', { className: 'page' }, el('h1', { textContent: 'Đang xử lý bản thu' }), el('progress', {}),
      el('p', { className: 'dim', textContent: 'Máy đang căn giọng theo độ trễ của loa và lọc bớt tiếng nhạc. Có thể mất vài phút.' })));
    const body = new FormData();
    body.append('file', file, 'recording.wav');
    body.append('key', settings.key);
    body.append('song_start', start);
    body.append('fallback_delay', Math.min(2, speaker.recording));
    try {
      const take = await api(`${base}/takes`, { method: 'POST', body });
      if (take.delayMeasured) speaker.save(take.delay);
      if (state.current === id) await openTake(song, take);
    } catch (error) {
      toast(`Chưa lưu được bản thu. ${error.message}`);
      if (state.current === id) await openSong(id);
    }
  }
  player.onEnd = () => { if (player.capture) finish(); else update(); };

  let scrubbing = false;
  position.addEventListener('input', () => { scrubbing = true; elapsed.textContent = clock(+position.value); });
  position.addEventListener('change', () => { scrubbing = false; player.seek(+position.value); update(); });

  const view = el('section', { className: 'sing' },
    el('header', {},
      el('div', {}, el('h2', { textContent: song.title }), el('p', { className: 'dim', textContent: song.artist })),
      menu,
      el('button', { textContent: 'Toàn màn hình', onclick: () => (document.fullscreenElement ? document.exitFullscreen() : view.requestFullscreen()) })),
    lyrics.lines.length ? stage.node : el('div', { className: 'stage' }, el('h2', { textContent: 'Bài này chưa có lời' }),
      el('div', {}, el('button', { className: 'primary', textContent: 'Thêm lời', onclick: () => openLyrics(song) }))),
    el('div', { className: 'controls' },
      el('div', { className: 'time' }, elapsed, position, el('span', { textContent: clock(player.duration) })),
      el('div', { className: 'deck' }, el('div', { className: 'key', role: 'group', 'aria-label': 'Tông' }, el('span', { className: 'dim', textContent: 'Tông' }), down, keyValue, up), again, play, record, recording)));
  show(view);
  update();

  let frame;
  const tick = () => {
    const time = player.time;
    stage.draw(time - settings.lyricOffset);
    if (!scrubbing) { position.value = time; elapsed.textContent = clock(time); }
    if (player.capture) meter.style.width = percent(Math.min(1, player.level * 1.5));
    frame = requestAnimationFrame(tick);
  };
  tick();
  const keys = (event) => {
    if (event.code !== 'Space' || event.target.closest('button,input,textarea')) return;
    event.preventDefault();
    if (!player.capture) play.click();
  };
  document.addEventListener('keydown', keys);
  leave = () => { cancelAnimationFrame(frame); document.removeEventListener('keydown', keys); player.close(); };
}

const NOTES = {
  lyrics_from_listening: 'Không tìm thấy lời có sẵn nên máy tự nghe ra lời. Nên đọc lại và sửa chữ sai.',
  lyrics_missing_part: 'Có đoạn ca sĩ hát mà chưa có lời, thường là điệp khúc lặp lại. Hãy bổ sung trong phần sửa lời.',
  lyrics_too_long: 'Lời đã nhập dài hơn bản nhạc nên máy tự nghe ra lời. Hãy kiểm tra lại.',
  no_guide_vocal: 'Bản nhạc này không có giọng hát nên thời gian của lời chỉ là ước lượng.',
};

async function openOptions(song, settings, save, player) {
  const back = el('button', { textContent: 'Quay lại hát', onclick: guarded(() => openSong(song.id)) });
  const takes = await api(`songs/${song.id}/takes`);
  const title = el('input', { value: song.title }), artist = el('input', { value: song.artist });
  show(el('div', { className: 'page' },
    el('div', { className: 'row' }, el('h1', { className: 'grow', textContent: song.title }), back),
    ...song.warnings.filter((w) => NOTES[w]).map((w) => el('p', { className: 'card', textContent: NOTES[w] })),
    el('div', { className: 'card' },
      song.hasGuideVocal && slider('Giọng ca sĩ hát mẫu', settings.guideVolume, { change(v) { settings.guideVolume = v; save(); } }),
      slider('Lời hiện sớm hoặc muộn', settings.lyricOffset, { min: -2, max: 2, step: 0.05, format: signed, change(v) { settings.lyricOffset = v; save(); } }),
      el('div', {}, el('button', { textContent: 'Sửa lời', onclick: () => openLyrics(song) }))),
    takes.length > 0 && el('div', { className: 'card' }, el('h2', { textContent: 'Bản thu' }), ...takes.map((take) => el('div', { className: 'row' },
      el('span', { className: 'grow', textContent: `${new Date(take.createdAt * 1000).toLocaleString('vi-VN', { dateStyle: 'medium', timeStyle: 'short' })}, tông ${keyName(take.key)}` }),
      el('button', { textContent: 'Nghe lại', onclick: guarded(() => openTake(song, take)) })))),
    el('form', { className: 'card', onsubmit: guarded(async () => {
      await api(`songs/${song.id}`, { method: 'PATCH', json: { title: title.value, artist: artist.value } });
      await refresh();
      toast('Đã lưu tên bài.');
    }) }, el('label', {}, el('span', { textContent: 'Tên bài' }), title), el('label', {}, el('span', { textContent: 'Ca sĩ' }), artist),
    el('div', {}, el('button', { textContent: 'Lưu tên' }))),
    el('div', {}, el('button', { className: 'danger', textContent: 'Xoá bài này khỏi máy tính', onclick: guarded(async () => {
      if (!confirm(`Xoá "${song.title}" và mọi bản thu của bài khỏi máy tính? Bài đã tải về iPhone vẫn còn.`)) return;
      await api(`songs/${song.id}`, { method: 'DELETE' });
      await refresh();
      openCreate();
    }) }))));
}

async function openLyrics(song) {
  const { lines } = await api(`songs/${song.id}/files/lyrics.json`);
  const text = el('textarea', { rows: 18, value: lines.map((l) => l.words.map((w) => w.text).join(' ')).join('\n') });
  const submit = el('button', { className: 'primary', textContent: 'Khớp lại và lưu' });
  show(el('form', { className: 'page', onsubmit: guarded(async () => {
    submit.disabled = true;
    submit.textContent = 'Đang khớp…';
    try {
      await api(`songs/${song.id}/align`, { method: 'POST', json: { text: text.value } });
      await refresh();
      await openSong(song.id);
    } finally { submit.disabled = false; submit.textContent = 'Khớp lại và lưu'; }
  }) },
  el('h1', { textContent: 'Sửa lời' }),
  el('label', {}, el('span', { textContent: 'Mỗi câu một dòng. Đoạn nào ca sĩ hát lặp lại thì ghi lại đủ số lần.' }), text),
  el('div', { className: 'row' }, submit, el('button', { type: 'button', textContent: 'Huỷ', onclick: guarded(() => openSong(song.id)) }))));
}

// --- nghe lại ---
async function openTake(song, take) {
  const base = `songs/${song.id}/takes/${take.id}`;
  const filtered = take.segments[0].file.startsWith('voice');
  const [music, voice] = await Promise.all([bytes(`songs/${song.id}/files/instrumental.m4a`), bytes(`${base}/${filtered ? 'voice' : 'raw'}.m4a`)]);
  const mixer = await TakeMixer.open(take, music, voice);
  let saving;
  const set = (name) => (value) => {
    mixer.set(name, value);
    clearTimeout(saving);
    saving = setTimeout(guarded(() => api(`${base}/mix`, { method: 'PUT', json: mixer.mix })), 400);
  };
  const play = el('button', { className: 'primary play', onclick: () => { if (mixer.playing) mixer.pause(); else mixer.play(); update(); } });
  const update = () => { play.replaceChildren(icon(mixer.playing ? 'pause' : 'play')); play.setAttribute('aria-label', mixer.playing ? 'Tạm dừng' : 'Phát'); };
  const position = el('input', { type: 'range', min: 0, max: mixer.duration, step: 0.1, value: 0, 'aria-label': 'Vị trí trong bản thu' });
  const elapsed = el('span', { textContent: '0:00' });
  let scrubbing = false;
  position.addEventListener('input', () => { scrubbing = true; });
  position.addEventListener('change', () => { scrubbing = false; mixer.seek(+position.value); });
  const save = el('button', { className: 'primary', textContent: 'Xuất file âm thanh', onclick: guarded(async () => {
    save.disabled = true;
    save.textContent = 'Đang xuất…';
    try {
      const body = new FormData();
      body.append('file', await mixer.export(), 'mix.wav');
      const { path } = await api(`songs/${song.id}/export`, { method: 'POST', body });
      toast(`Đã lưu ${path}`);
    } finally { save.disabled = false; save.textContent = 'Xuất file âm thanh'; }
  }) });
  show(el('div', { className: 'page' },
    el('div', { className: 'row' }, el('div', { className: 'grow' }, el('h1', { textContent: 'Nghe lại' }),
      el('p', { className: 'dim', textContent: `${song.title}, tông ${keyName(take.key)}` })),
    el('button', { textContent: 'Hát tiếp', onclick: guarded(() => openSong(song.id)) })),
    el('div', { className: 'time' }, play, elapsed, position, el('span', { textContent: clock(mixer.duration) })),
    el('div', { className: 'card' },
      slider('Giọng bạn', mixer.mix.voice, { change: set('voice') }),
      slider('Nhạc nền', mixer.mix.music, { change: set('music') }),
      slider('Độ vang', mixer.mix.reverb, { change: set('reverb') }),
      slider('Giọng sớm hoặc muộn', mixer.mix.voiceOffset, { min: -0.5, max: 0.5, step: 0.01, format: signed, change: set('voiceOffset') }),
      filtered && el('label', { className: 'check' }, el('input', { type: 'checkbox', checked: true, onchange: guarded(async (event) => {
        await mixer.replaceVoice(await bytes(`${base}/${event.target.checked ? 'voice' : 'raw'}.m4a`));
      }) }), el('span', { textContent: 'Lọc tiếng nhạc lọt vào micro' }))),
    el('div', { className: 'row' }, save, el('button', { className: 'danger', textContent: 'Xoá bản thu', onclick: guarded(async () => {
      if (!confirm('Xoá bản thu này?')) return;
      await api(base, { method: 'DELETE' });
      await openSong(song.id);
    }) }))));
  update();
  const timer = setInterval(() => {
    if (mixer.playing && mixer.time >= mixer.duration) { mixer.pause(); update(); }
    if (!scrubbing) position.value = mixer.time;
    elapsed.textContent = clock(mixer.time);
  }, 100);
  leave = () => { clearInterval(timer); mixer.close(); };
}

// --- cài đặt ---
async function openSettings() {
  state.current = null;
  drawSongs();
  const result = el('p', { className: 'dim', textContent: speaker.measured ? `Loa đang trễ ${Math.round(speaker.recording * 1000)} mili giây.` : 'Chưa đo.' });
  const measure = el('button', { textContent: 'Đo độ trễ loa', onclick: guarded(async () => {
    measure.disabled = true;
    result.textContent = 'Đang phát tiếng thử, giữ yên lặng vài giây…';
    try {
      const body = new FormData();
      body.append('file', await recordTestSound(), 'test.wav');
      const found = await api('latency', { method: 'POST', body });
      if (found.reliable) speaker.save(found.delay);
      result.textContent = found.reliable ? `Loa đang trễ ${Math.round(found.delay * 1000)} mili giây. Lời đã được căn theo.`
        : 'Micro không nghe rõ tiếng thử. Tăng âm lượng loa, đặt micro gần loa rồi đo lại.';
    } catch (error) { result.textContent = error.message; }
    measure.disabled = false;
    await fillDevices();
  }) });
  const devices = el('select', { onchange: () => { microphone.id = devices.value; } });
  const fillDevices = async () => {
    const list = await microphone.list();
    devices.replaceChildren(el('option', { value: '', textContent: 'Micro mặc định của Windows' }),
      ...list.filter((d) => !['default', 'communications'].includes(d.deviceId)).map((d, i) => el('option', { value: d.deviceId, textContent: d.label || `Micro ${i + 1}` })));
    devices.value = microphone.id;
  };
  await fillDevices();
  const auto = state.app?.autostart;
  show(el('div', { className: 'page' }, el('h1', { textContent: 'Cài đặt' }),
    el('div', { className: 'card' }, el('h2', { textContent: 'Ghép nối iPhone' }),
      el('img', { id: 'qr', alt: 'Mã QR để ghép nối app trên iPhone', src: `/api/pair.svg?key=${encodeURIComponent(token)}` }),
      el('p', { className: 'dim', textContent: 'Mở Camera trên iPhone, quét mã này rồi chọn mở bằng app Karaoke. Hai máy phải dùng chung Wi-Fi. Không gửi mã này cho người lạ.' })),
    el('div', { className: 'card' }, el('h2', { textContent: 'Loa và micro' }),
      el('label', {}, el('span', { textContent: 'Micro' }), devices,
        el('span', { textContent: 'Dùng được micro của loa Bluetooth. Khi thu, Windows chuyển loa sang chế độ đàm thoại nên nhạc nghe kém đi; hát không thu thì nhạc vẫn đầy đủ.' })),
      el('div', { className: 'row' }, measure, result),
      slider('Độ trễ của loa khi hát không thu', speaker.playing, { max: 0.8, step: 0.01, format: (v) => `${Math.round(v * 1000)} mili giây`, change(v) { speaker.playing = v; } }),
      el('p', { className: 'dim', textContent: 'Nếu lời chạy trước nhạc khi hát không thu, kéo thanh trên sang phải.' }),
      el('p', { className: 'dim', textContent: 'Đo lại mỗi khi đổi loa. App cũng tự cập nhật sau mỗi lần thu bằng loa ngoài.' })),
    auto !== null && auto !== undefined && el('label', { className: 'check card' }, el('input', { type: 'checkbox', checked: auto,
      onchange: guarded(async (event) => { state.app.autostart = await api(`app/autostart?enabled=${event.target.checked}`, { method: 'PUT' }); }) }),
    el('span', { textContent: 'Tự chạy ẩn khi mở máy, để iPhone gửi bài bất cứ lúc nào' }))));
}

$('new').onclick = openCreate;
$('settings').onclick = guarded(openSettings);
$('search').oninput = drawSongs;
drawSongs();
openCreate();
(async function poll() {
  try { await refresh(); if ($('toast').textContent.startsWith('Karaoke Studio đã dừng')) $('toast').textContent = ''; }
  catch (error) { toast(error.message); }
  setTimeout(poll, 2000);
})();
