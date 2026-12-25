import { readerCore } from '@kit.ReaderKit';
import { CrashLog } from './CrashLog';

/**
 * 跨阅读页实例复用 ReaderKit 会话（模块由 EntryAbility 常驻持有，不随页面重载清零）。
 * 快速进出时若立即 releaseBook 会打断正在进行的排版，导致后续 init + startPlay 不再回调 pageShow；
 * 因此退页只延迟释放，短时间内再次进入则取消释放并复用已初始化的 controller。
 */
export class ReaderSession {
  static controller: readerCore.ReaderComponentController | null = null;
  static inited: boolean = false;
  private static releaseTimer: number = -1;

  /** 由 EntryAbility 调用，保证本模块在应用启动时即完成求值并常驻 */
  static keepAlive(): void {
    // 仅用于持有模块引用
  }

  static cancelRelease(): void {
    if (ReaderSession.releaseTimer >= 0) {
      clearTimeout(ReaderSession.releaseTimer);
      ReaderSession.releaseTimer = -1;
      CrashLog.record('排版监控', 'session cancel pending release', '');
    }
  }

  static acquire(): readerCore.ReaderComponentController {
    ReaderSession.cancelRelease();
    if (ReaderSession.controller === null) {
      ReaderSession.controller = new readerCore.ReaderComponentController();
      ReaderSession.inited = false;
      CrashLog.record('排版监控', 'session create controller', '');
    } else {
      CrashLog.record('排版监控', `session reuse controller inited=${ReaderSession.inited}`, '');
    }
    return ReaderSession.controller;
  }

  static attach(data: readerCore.ReaderComponentController): void {
    ReaderSession.controller = data;
  }

  static scheduleRelease(): void {
    ReaderSession.cancelRelease();
    ReaderSession.releaseTimer = setTimeout(() => {
      ReaderSession.releaseTimer = -1;
      const current: readerCore.ReaderComponentController | null = ReaderSession.controller;
      if (current !== null) {
        try {
          current.releaseBook();
          CrashLog.record('排版监控', 'session delayed releaseBook ok', '');
        } catch (err) {
          CrashLog.record('排版监控', `session delayed releaseBook failed: ${JSON.stringify(err)}`, '');
        }
      }
      ReaderSession.controller = null;
      ReaderSession.inited = false;
    }, 2500);
    CrashLog.record('排版监控', 'session schedule release in 2500ms', '');
  }

  static releaseNow(): void {
    ReaderSession.cancelRelease();
    const current: readerCore.ReaderComponentController | null = ReaderSession.controller;
    if (current !== null) {
      try {
        current.releaseBook();
        CrashLog.record('排版监控', 'session releaseNow ok', '');
      } catch (err) {
        CrashLog.record('排版监控', `session releaseNow failed: ${JSON.stringify(err)}`, '');
      }
    }
    ReaderSession.controller = null;
    ReaderSession.inited = false;
  }
}
