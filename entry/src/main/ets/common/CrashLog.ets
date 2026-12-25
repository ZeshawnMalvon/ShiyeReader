import { common, errorManager } from '@kit.AbilityKit';
import { process } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { fileIo as fs } from '@kit.CoreFileKit';

const TAG: string = 'ShiyueCrash';
const FILE_NAME: string = 'crash.log';
const MAX_BYTES: number = 128 * 1024;
const KEEP_LINES: number = 200;
const MAX_MESSAGE: number = 600;
const MAX_STACK: number = 8000;

export interface CrashEntry {
  time: string;
  source: string;
  message: string;
  stack: string;
}

/** 系统 JS 崩溃观察者：errorManager 回调在进程结束前触发，因此同步写文件 */
let crashObserver: errorManager.ErrorObserver = {
  onUnhandledException: (errMsg: string): void => {
    const text: string = typeof errMsg === 'string' ? errMsg.trim() : '';
    CrashLog.record('应用崩溃', text.length > 0 ? text : '未知异常', '');
    // 注册观察者后系统不会自动结束进程；日志同步落盘后主动退出，保持「崩溃即退出」的表现
    try {
      const pm: process.ProcessManager = new process.ProcessManager();
      pm.exit(0);
    } catch (err) {
      // 忽略退出失败
    }
  }
};

export class CrashLog {
  private static filePath: string = '';
  private static installed: boolean = false;
  private static warned: boolean = false;

  /** 在 UIAbility.onCreate 中调用：注册崩溃观察者并定位日志文件 */
  static init(context: common.UIAbilityContext): void {
    if (CrashLog.installed) {
      return;
    }
    CrashLog.installed = true;
    CrashLog.filePath = `${context.filesDir}/${FILE_NAME}`;
    CrashLog.purgeFalseStartup();
    try {
      errorManager.on('error', crashObserver);
    } catch (err) {
      hilog.warn(0x0000, TAG, 'register crash observer failed');
    }
    try {
      errorManager.on('unhandledRejection', (reason: Object) => {
        try {
          if (reason instanceof Error) {
            const name: string = reason.name && reason.name.length > 0 ? reason.name : 'Error';
            CrashLog.record('未处理拒绝', `${name}: ${reason.message}`, reason.stack ?? '');
          } else {
            CrashLog.record('未处理拒绝', `${reason}`, '');
          }
        } catch (e) {
          // 回调内不能再抛出
        }
      });
    } catch (err) {
      hilog.warn(0x0000, TAG, 'register rejection observer failed');
    }
  }

  /** 同步追加一条日志。可在崩溃回调中安全调用，内部吞掉所有异常 */
  static record(source: string, message: string, stack: string): void {
    if (CrashLog.filePath.length === 0) {
      return;
    }
    try {
      const entry: CrashEntry = {
        time: CrashLog.formatTime(new Date()),
        source: source,
        message: CrashLog.clip(message, MAX_MESSAGE),
        stack: CrashLog.clip(stack, MAX_STACK)
      };
      const line: string = `${JSON.stringify(entry)}\n`;
      const file = fs.openSync(CrashLog.filePath, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.APPEND);
      try {
        fs.writeSync(file.fd, line);
      } finally {
        fs.closeSync(file);
      }
      CrashLog.trimIfNeeded();
    } catch (err) {
      if (!CrashLog.warned) {
        CrashLog.warned = true;
        hilog.warn(0x0000, TAG, 'write crash log failed');
      }
    }
  }

  /** 读取全部记录，最新的在前 */
  static list(): CrashEntry[] {
    const lines: string[] = CrashLog.readLines();
    const out: CrashEntry[] = [];
    for (let i: number = lines.length - 1; i >= 0; i--) {
      try {
        const parsed: CrashEntry = JSON.parse(lines[i]) as CrashEntry;
        if (!parsed || typeof parsed.message !== 'string') {
          continue;
        }
        out.push({
          time: typeof parsed.time === 'string' ? parsed.time : '',
          source: typeof parsed.source === 'string' ? parsed.source : '异常',
          message: parsed.message,
          stack: typeof parsed.stack === 'string' ? parsed.stack : ''
        });
      } catch (err) {
        // 跳过损坏行
      }
    }
    return out;
  }

  static clear(): void {
    try {
      if (CrashLog.filePath.length > 0 && fs.accessSync(CrashLog.filePath)) {
        fs.unlinkSync(CrashLog.filePath);
      }
    } catch (err) {
      hilog.warn(0x0000, TAG, 'clear crash log failed');
    }
  }

  /** 拼成可复制的纯文本 */
  static toText(entries: CrashEntry[]): string {
    const blocks: string[] = [];
    for (let i: number = 0; i < entries.length; i++) {
      const e: CrashEntry = entries[i];
      let block: string = `[${e.time}] ${e.source}\n${e.message}`;
      if (e.stack.length > 0) {
        block += `\n${e.stack}`;
      }
      blocks.push(block);
    }
    return blocks.join('\n\n');
  }

  private static readLines(): string[] {
    try {
      if (CrashLog.filePath.length === 0 || !fs.accessSync(CrashLog.filePath)) {
        return [];
      }
      const raw: string = fs.readTextSync(CrashLog.filePath);
      return raw.split('\n').filter((line: string) => line.trim().length > 0);
    } catch (err) {
      return [];
    }
  }

  /** 清理旧版本把 loadContent 成功回调（code 0）误记为启动失败的历史条目 */
  private static purgeFalseStartup(): void {
    const lines: string[] = CrashLog.readLines();
    if (lines.length === 0) {
      return;
    }
    const kept: string[] = [];
    let changed: boolean = false;
    for (let i: number = 0; i < lines.length; i++) {
      const line: string = lines[i];
      try {
        const parsed: CrashEntry = JSON.parse(line) as CrashEntry;
        if (parsed && parsed.source === '启动失败' && typeof parsed.message === 'string' &&
            parsed.message.indexOf('loadContent:') === 0 && parsed.message.indexOf('(code 0)') >= 0) {
          changed = true;
          continue;
        }
      } catch (err) {
        // 损坏行保留，不擅自丢弃
      }
      kept.push(line);
    }
    if (!changed) {
      return;
    }
    try {
      const content: string = kept.length > 0 ? `${kept.join('\n')}\n` : '';
      const file = fs.openSync(CrashLog.filePath, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, content);
      } finally {
        fs.closeSync(file);
      }
    } catch (err) {
      hilog.warn(0x0000, TAG, 'purge false startup failed');
    }
  }

  /** 文件过大时只保留最近若干条，避免无限增长 */
  private static trimIfNeeded(): void {
    try {
      const stat = fs.statSync(CrashLog.filePath);
      if (stat.size <= MAX_BYTES) {
        return;
      }
      const lines: string[] = CrashLog.readLines();
      const kept: string[] = lines.slice(Math.max(0, lines.length - KEEP_LINES));
      const content: string = kept.length > 0 ? `${kept.join('\n')}\n` : '';
      const file = fs.openSync(CrashLog.filePath, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, content);
      } finally {
        fs.closeSync(file);
      }
    } catch (err) {
      hilog.warn(0x0000, TAG, 'trim crash log failed');
    }
  }

  private static clip(text: string, max: number): string {
    if (text.length <= max) {
      return text;
    }
    return `${text.substring(0, max)}…（已截断）`;
  }

  private static pad(value: number): string {
    return value < 10 ? `0${value}` : `${value}`;
  }

  private static formatTime(date: Date): string {
    const y: number = date.getFullYear();
    const mo: string = CrashLog.pad(date.getMonth() + 1);
    const d: string = CrashLog.pad(date.getDate());
    const h: string = CrashLog.pad(date.getHours());
    const mi: string = CrashLog.pad(date.getMinutes());
    const s: string = CrashLog.pad(date.getSeconds());
    return `${y}-${mo}-${d} ${h}:${mi}:${s}`;
  }
}
