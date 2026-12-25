import { AbilityConstant, Configuration, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { BookStore } from '../common/BookStore';
import { CrashLog } from '../common/CrashLog';
import { ImmersiveWindow } from '../common/ImmersiveWindow';
import { ReaderSession } from '../common/ReaderSession';

const TAG: string = 'ShiyueAbility';

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    AppStorage.setOrCreate('booksVersion', 0);
    CrashLog.init(this.context);
    ReaderSession.keepAlive();
    hilog.info(0x0000, TAG, 'onCreate');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    BookStore.init(this.context).catch((err: Error) => {
      hilog.error(0x0000, TAG, 'BookStore init failed: %{public}s', err.message);
      CrashLog.record('启动失败', `BookStore init: ${err.message}`, typeof err.stack === 'string' ? err.stack : '');
    });
    // 启动时先同步读取保存的外观模式，在内容创建前把应用切到对应色彩模式，
    // 这样全应用的沉浸材质、弹窗和资源色从第一帧起就是正确明暗；跟随系统时按系统当前深浅色决定首帧
    const mode: string = BookStore.readThemeModeSync(this.context);
    const systemDark: boolean = this.context.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    const night: boolean = mode === 'dark' ? true : (mode === 'light' ? false : systemDark);
    ImmersiveWindow.init(windowStage, this.context, mode, night);
    windowStage.loadContent('pages/Index', (err: BusinessError) => {
      // loadContent 成功时仍可能回调 code=0 的空 BusinessError，必须按错误码判断
      if (err && err.code !== 0) {
        hilog.error(0x0000, TAG, 'loadContent failed: %{public}s', err.message);
        CrashLog.record('启动失败', `loadContent: ${err.message} (code ${err.code})`, '');
      }
    });
  }

  onForeground(): void {
    AppStorage.setOrCreate('booksVersion', (AppStorage.get<number>('booksVersion') ?? 0) + 1);
  }

  /** 系统配置变化（含系统深浅色切换）：跟随系统模式下实时同步应用明暗，固定浅色/深色不受影响 */
  onConfigurationUpdate(newConfig: Configuration): void {
    try {
      const systemDark: boolean = newConfig.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
      ImmersiveWindow.onSystemColorModeChange(systemDark);
    } catch (err) {
      hilog.warn(0x0000, TAG, 'onConfigurationUpdate failed');
    }
  }
}
