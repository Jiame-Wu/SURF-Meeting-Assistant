'use strict';
(function(root) {
  class SpeechGate {
    constructor(threshold = .004) { this.threshold = threshold; this.reset(); }
    reset() { this.active = false; this.elapsed = 0; this.quiet = 0; this.preroll = new Uint8Array(); }
    consume(pcm, rms) {
      const duration = pcm.byteLength / 48000;
      if (!this.active) {
        const merged = new Uint8Array(this.preroll.length + pcm.length);
        merged.set(this.preroll); merged.set(pcm, this.preroll.length);
        this.preroll = merged.slice(-14400);
        if (rms < this.threshold) return {audio: new Uint8Array(), commit: false};
        this.active = true; this.elapsed = this.preroll.length / 48000; this.quiet = 0;
        const audio = this.preroll; this.preroll = new Uint8Array(); return {audio, commit: false};
      }
      this.elapsed += duration; this.quiet = rms < this.threshold ? this.quiet + duration : 0;
      const commit = (this.quiet >= .9 && this.elapsed >= .3) || this.elapsed >= 18;
      if (commit) { this.active = false; this.elapsed = 0; this.quiet = 0; }
      return {audio: pcm, commit};
    }
    flush() { const commit = this.active && this.elapsed >= .12; this.reset(); return commit; }
  }
  class TranscriptLedger {
    constructor() { this.order = []; this.partials = new Map(); this.finals = new Map(); this.delivered = new Set(); this.failures = new Set(); }
    ingest(e) {
      const id = e.item_id; if (!id) return [];
      if (e.type === 'input_audio_buffer.committed' && !this.order.includes(id)) this.order.push(id);
      if (e.type === 'conversation.item.input_audio_transcription.delta') this.partials.set(id, (this.partials.get(id) || '') + (e.delta || ''));
      if (e.type === 'conversation.item.input_audio_transcription.completed') { this.finals.set(id, e.transcript || ''); this.partials.delete(id); }
      if (e.type === 'conversation.item.input_audio_transcription.failed') { this.failures.add(id); this.partials.delete(id); }
      const ready = [];
      for (const item of this.order) {
        if (this.delivered.has(item)) continue;
        if (this.failures.has(item)) { this.delivered.add(item); continue; }
        if (!this.finals.has(item)) break;
        ready.push(this.finals.get(item)); this.delivered.add(item);
      }
      // Retain pending items, but avoid unbounded growth during long meetings.
      while (this.order.length > 250 && this.delivered.has(this.order[0])) {
        const old = this.order.shift(); this.finals.delete(old); this.partials.delete(old); this.delivered.delete(old); this.failures.delete(old);
      }
      return ready;
    }
    get partialText() { return [...this.partials.values()].join(' '); }
  }
  function envelope(raw) {
    const q = raw.indexOf('QUESTION:'), a = raw.indexOf('\nANSWER:'), s = raw.indexOf('\nSUPPORT:');
    return {none: raw.trim() === 'NONE', question: q >= 0 && a > q ? raw.slice(q + 9, a).trim() : '', answer: a >= 0 ? raw.slice(a + 8, s > a ? s : undefined).trim() : '', support: s >= 0 ? raw.slice(s + 9).trim() : ''};
  }
  class SSEDecoder {
    constructor() { this.buffer = ''; this.data = []; }
    push(text, final = false) {
      this.buffer += text; const events = [];
      const dispatch = () => { if (this.data.length) { const value = this.data.join('\n'); this.data = []; if (value !== '[DONE]') events.push(JSON.parse(value)); } };
      let index;
      while ((index = this.buffer.indexOf('\n')) >= 0) {
        const line = this.buffer.slice(0, index).replace(/\r$/, ''); this.buffer = this.buffer.slice(index + 1);
        if (line === '') dispatch(); else if (line.startsWith('data:')) this.data.push(line.slice(5).replace(/^ /, ''));
      }
      if (final && (this.buffer || this.data.length)) {
        if (this.buffer.startsWith('data:')) this.data.push(this.buffer.slice(5).replace(/^ /, ''));
        this.buffer = ''; dispatch();
      }
      return events;
    }
  }
  function sessionConfig({surf=true}={}) {
    return {type:'session.update', session:{type:'transcription', audio:{input:{format:{type:'audio/pcm',rate:24000}, transcription:{model:'gpt-live-transcribe',languages:['en'],delay:'low',prompt:surf?'English research discussion on temperature sensing, calibration and moving averages.':'English meeting or interview. Transcribe accurately, preserving technical terms, numbers and uncertainty.',keywords:surf?['temperature','calibration','moving average','standard deviation']:[]},turn_detection:null}}}};
  }
  const exported = {SpeechGate, TranscriptLedger, envelope, SSEDecoder, sessionConfig};
  if (typeof module !== 'undefined') module.exports = exported; else root.SurfCore = exported;
})(typeof globalThis !== 'undefined' ? globalThis : this);
