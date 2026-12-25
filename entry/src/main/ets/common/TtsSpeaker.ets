import { textToSpeech } from '@kit.CoreSpeechKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG: string = 'ShiyueTts';
const CHUNK_LIMIT: number = 180;

export interface TtsListener {
  onState: (state: string) => void;
  onProgress: (index: number, total: number, spokenChars: number, preview: string) => void;
  onFinish: () => void;
  onError: (message: string) => void;
}

/**
 * 基于 Core Speech Kit 的离线朗读控制器：
 * 把一章文字切成小段，逐段 speak；每段播放完成后推进到下一段，全部读完回调 onFinish。
 * 只负责“读”，翻章与界面由页面层处理。
 */
export class TtsSpeaker {
  private engine: textToSpeech.TextToSpeechEngine | null = null;
  private enginePerson: number = -1;
  private person: number = 13;
  private speed: number = 1.0;
  private chunks: string[] = [];
  private cursor: number = 0;
  private state: string = 'idle';
  private seq: number = 0;
  private activeReq: string = '';
  private listener: TtsListener;

  constructor(listener: TtsListener) {
    this.listener = listener;
  }

  static describeError(err: Object | null | undefined, fallback: string): string {
    if (err === null || err === undefined) {
      return fallback;
    }
    const be: BusinessError = err as BusinessError;
    const code: number = typeof be.code === 'number' ? be.code : -1;
    if (code === 1002300003) {
      return '该音色不可用或尚未下载';
    }
    if (code === 1002300002) {
      return '当前设备不支持该语种';
    }
    if (code === 1002300001) {
      return '语音引擎初始化失败';
    }
    const msg: string = typeof be.message === 'string' && be.message.length > 0 ? be.message : fallback;
    return code > 0 ? `${fallback}（${code}）` : msg;
  }

  /** 尝试下载指定音色（男声 21 需先下载） */
  static async downloadVoice(person: number): Promise<boolean> {
    return new Promise<boolean>((resolve: (value: boolean) => void) => {
      let settled: boolean = false;
      const done = (ok: boolean): void => {
        if (!settled) {
          settled = true;
          resolve(ok);
        }
      };
      try {
        const params: textToSpeech.VoiceDownload = {
          requestId: `shiyue_dl_${Date.now()}`,
          language: 'zh-CN',
          person: person,
          style: 'interaction-broadcast'
        };
        textToSpeech.downloadVoice(params, (err: BusinessError, resp: textToSpeech.DownloadResponse) => {
          if (err && err.code !== 0) {
            hilog.warn(0x0000, TAG, 'downloadVoice failed: %{public}s', `${err.code}`);
            done(false);
            return;
          }
          try {
            resp.on('complete', (info: textToSpeech.VoiceInfo) => {
              done(true);
            });
            resp.on('error', (e: BusinessError) => {
              hilog.warn(0x0000, TAG, 'downloadVoice error: %{public}s', `${e.code}`);
              done(false);
            });
          } catch (inner) {
            done(false);
          }
        });
      } catch (err) {
        done(false);
      }
    });
  }

  /** 把整章文本切成语义较完整的小段，避免单次合成过长导致等待 */
  static splitText(raw: string): string[] {
    const text: string = raw.replace(/\r\n/g, '\n').replace(/\r/g, '\n');
    const enders: string = '。！？!?…；;\n';
    const closers: string = '\u201d\u2019\u300d\u300f\uff09)';
    const sentences: string[] = [];
    let buf: string = '';
    for (let i: number = 0; i < text.length; i++) {
      const ch: string = text.charAt(i);
      buf += ch;
      if (enders.indexOf(ch) >= 0) {
        const next: string = i + 1 < text.length ? text.charAt(i + 1) : '';
        if (next.length > 0 && closers.indexOf(next) >= 0) {
          continue;
        }
        if (buf.trim().length > 0) {
          sentences.push(buf);
        }
        buf = '';
      }
    }
    if (buf.trim().length > 0) {
      sentences.push(buf);
    }

    const chunks: string[] = [];
    let cur: string = '';
    for (let i: number = 0; i < sentences.length; i++) {
      let s: string = sentences[i].replace(/\s+/g, ' ').trim();
      while (s.length > CHUNK_LIMIT) {
        if (cur.length > 0) {
          chunks.push(cur);
          cur = '';
        }
        chunks.push(s.substring(0, CHUNK_LIMIT));
        s = s.substring(CHUNK_LIMIT);
      }
      if (s.length === 0) {
        continue;
      }
      if (cur.length + s.length > CHUNK_LIMIT && cur.length > 0) {
        chunks.push(cur);
        cur = '';
      }
      cur += s;
    }
    if (cur.length > 0) {
      chunks.push(cur);
    }
    // 过滤纯标点/空白段
    const out: string[] = [];
    for (let i: number = 0; i < chunks.length; i++) {
      if (/[\u4e00-\u9fa5A-Za-z0-9]/.test(chunks[i])) {
        out.push(chunks[i]);
      }
    }
    return out;
  }

  isPlaying(): boolean {
    return this.state === 'playing';
  }

  isPaused(): boolean {
    return this.state === 'paused';
  }

  getPerson(): number {
    return this.person;
  }

  getSpeed(): number {
    return this.speed;
  }

  /** 加载引擎（同音色复用）；失败时抛出带说明的 Error */
  async prepare(person: number): Promise<void> {
    this.person = person;
    await this.ensureEngine(false);
  }

  async setPerson(person: number): Promise<void> {
    if (person === this.person && this.engine !== null) {
      return;
    }
    const wasPlaying: boolean = this.state === 'playing';
    const hasMore: boolean = this.chunks.length > 0 && this.cursor < this.chunks.length;
    this.state = 'paused';
    this.silence();
    const oldPerson: number = this.person;
    this.person = person;
    try {
      await this.ensureEngine(true);
    } catch (err) {
      this.person = oldPerson;
      let recovered: boolean = false;
      try {
        await this.ensureEngine(true);
        recovered = true;
      } catch (recoverErr) {
        this.engine = null;
        this.enginePerson = -1;
      }
      if (recovered && wasPlaying && hasMore) {
        this.state = 'playing';
        this.speakCurrent();
      } else if (recovered) {
        this.state = 'idle';
      }
      const msg: string = err instanceof Error ? err.message : '切换音色失败';
      throw new Error(msg);
    }
    if (wasPlaying && hasMore) {
      this.state = 'playing';
      this.speakCurrent();
    }
  }

  setSpeed(speed: number): void {
    const s: number = Math.min(2, Math.max(0.5, Math.round(speed * 10) / 10));
    if (s === this.speed) {
      return;
    }
    this.speed = s;
    if (this.state === 'playing' && this.engine !== null) {
      this.silence();
      this.activeReq = '';
      this.speakCurrent();
    }
  }

  async start(text: string): Promise<void> {
    const parts: string[] = TtsSpeaker.splitText(text);
    if (parts.length === 0) {
      throw new Error('本章没有可朗读的文字');
    }
    await this.ensureEngine(false);
    this.chunks = parts;
    this.cursor = 0;
    this.state = 'playing';
    this.listener.onState('playing');
    this.listener.onProgress(0, parts.length, 0, this.preview(parts[0]));
    this.speakCurrent();
  }

  pause(): void {
    if (this.state !== 'playing') {
      return;
    }
    this.state = 'paused';
    this.silence();
    this.activeReq = '';
    this.listener.onState('paused');
  }

  resume(): void {
    if (this.state !== 'paused' || this.chunks.length === 0 || this.cursor >= this.chunks.length) {
      return;
    }
    this.state = 'playing';
    this.listener.onState('playing');
    this.speakCurrent();
  }

  stop(): void {
    this.state = 'idle';
    this.activeReq = '';
    this.chunks = [];
    this.cursor = 0;
    this.silence();
    this.listener.onState('idle');
  }

  release(): void {
    this.state = 'idle';
    this.activeReq = '';
    this.chunks = [];
    this.cursor = 0;
    if (this.engine !== null) {
      try {
        this.engine.stop();
      } catch (err) {
        hilog.warn(0x0000, TAG, 'engine stop failed when release');
      }
      try {
        this.engine.shutdown();
      } catch (err) {
        hilog.warn(0x0000, TAG, 'engine shutdown failed');
      }
      this.engine = null;
      this.enginePerson = -1;
    }
  }

  private silence(): void {
    if (this.engine !== null) {
      try {
        this.engine.stop();
      } catch (err) {
        hilog.warn(0x0000, TAG, 'engine stop failed');
      }
    }
  }

  private preview(text: string): string {
    const clean: string = text.replace(/\s+/g, ' ').trim();
    return clean.length > 22 ? `${clean.substring(0, 22)}…` : clean;
  }

  private spokenCharsBefore(index: number): number {
    let sum: number = 0;
    const end: number = Math.min(index, this.chunks.length);
    for (let i: number = 0; i < end; i++) {
      sum += this.chunks[i].length;
    }
    return sum;
  }

  private async ensureEngine(force: boolean): Promise<void> {
    if (!force && this.engine !== null && this.enginePerson === this.person) {
      return;
    }
    if (this.engine !== null) {
      try {
        this.engine.stop();
      } catch (err) {
        hilog.warn(0x0000, TAG, 'old engine stop failed');
      }
      try {
        this.engine.shutdown();
      } catch (err) {
        hilog.warn(0x0000, TAG, 'old engine shutdown failed');
      }
      this.engine = null;
      this.enginePerson = -1;
    }
    const extra: Record<string, Object> = {
      'style': 'interaction-broadcast',
      'locate': 'CN',
      'name': 'ShiyueReaderTts'
    };
    const params: textToSpeech.CreateEngineParams = {
      language: 'zh-CN',
      person: this.person,
      online: 1,
      extraParams: extra
    };
    try {
      const created: textToSpeech.TextToSpeechEngine = await textToSpeech.createEngine(params);
      created.setListener(this.buildListener());
      this.engine = created;
      this.enginePerson = this.person;
    } catch (err) {
      const msg: string = TtsSpeaker.describeError(err as Object, '语音引擎初始化失败');
      hilog.error(0x0000, TAG, 'createEngine failed: %{public}s', msg);
      throw new Error(msg);
    }
  }

  private buildListener(): textToSpeech.SpeakListener {
    const listener: textToSpeech.SpeakListener = {
      onStart: (requestId: string, response: textToSpeech.StartResponse): void => {
        hilog.info(0x0000, TAG, 'speak start: %{public}s', response.audioType);
      },
      onComplete: (requestId: string, response: textToSpeech.CompleteResponse): void => {
        this.handleComplete(requestId, response);
      },
      onStop: (requestId: string, response: textToSpeech.StopResponse): void => {
        hilog.info(0x0000, TAG, 'speak stop: %{public}d', response.type);
      },
      onError: (requestId: string, errorCode: number, errorMessage: string): void => {
        this.handleError(requestId, errorCode, errorMessage);
      }
    };
    return listener;
  }

  private handleComplete(requestId: string, response: textToSpeech.CompleteResponse): void {
    if (requestId !== this.activeReq || this.state !== 'playing') {
      return;
    }
    if (response.type !== 1) {
      // type 0 仅表示合成完成，播放完成才是 type 1
      return;
    }
    this.activeReq = '';
    this.cursor++;
    if (this.cursor >= this.chunks.length) {
      this.state = 'idle';
      this.chunks = [];
      this.cursor = 0;
      this.listener.onState('idle');
      this.listener.onFinish();
      return;
    }
    this.listener.onProgress(this.cursor, this.chunks.length, this.spokenCharsBefore(this.cursor),
      this.preview(this.chunks[this.cursor]));
    this.speakCurrent();
  }

  private handleError(requestId: string, errorCode: number, errorMessage: string): void {
    if (requestId !== this.activeReq) {
      return;
    }
    this.activeReq = '';
    this.state = 'idle';
    hilog.error(0x0000, TAG, 'speak error: %{public}d %{public}s', errorCode, errorMessage);
    let msg: string = '朗读出错，请重试';
    if (errorCode === 1002300003) {
      msg = '该音色不可用，请换一个音色';
    } else if (errorCode === 1002300004 || errorCode === 1002300005) {
      msg = '语音合成失败，请重试';
    }
    this.listener.onState('idle');
    this.listener.onError(msg);
  }

  private speakCurrent(): void {
    if (this.state !== 'playing' || this.engine === null) {
      return;
    }
    if (this.cursor >= this.chunks.length) {
      return;
    }
    const reqId: string = `sy${Date.now()}_${++this.seq}`;
    this.activeReq = reqId;
    const extra: Record<string, Object> = {
      'queueMode': 0,
      'speed': this.speed,
      'volume': 1,
      'pitch': 1,
      'languageContext': 'zh-CN',
      'audioType': 'pcm',
      'soundChannel': 3,
      'playType': 1
    };
    const speakParams: textToSpeech.SpeakParams = {
      requestId: reqId,
      extraParams: extra
    };
    try {
      this.engine.speak(this.chunks[this.cursor], speakParams);
    } catch (err) {
      this.activeReq = '';
      this.state = 'idle';
      const msg: string = TtsSpeaker.describeError(err as Object, '朗读启动失败');
      hilog.error(0x0000, TAG, 'speak failed: %{public}s', msg);
      this.listener.onState('idle');
      this.listener.onError(msg);
    }
  }
}
