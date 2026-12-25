import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { BookStore } from '../common/BookStore';
import { CrashLog } from '../common/CrashLog';

const TAG: string = 'ShiyueAbility';

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    AppStorage.setOrCreate('booksVersion', 0);
    CrashLog.init(this.context);
    hilog.info(0x0000, TAG, 'onCreate');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    BookStore.init(this.context).catch((err: Error) => {
      hilog.error(0x0000, TAG, 'BookStore init failed: %{public}s', err.message);
      CrashLog.record('启动失败', `BookStore init: ${err.message}`, typeof err.stack === 'string' ? err.stack : '');
    });
    windowStage.loadContent('pages/Index', (err: BusinessError) => {
      if (err) {
        hilog.error(0x0000, TAG, 'loadContent failed: %{public}s', err.message);
        CrashLog.record('启动失败', `loadContent: ${err.message} (code ${err.code})`, '');
      }
    });
  }

  onForeground(): void {
    AppStorage.setOrCreate('booksVersion', (AppStorage.get<number>('booksVersion') ?? 0) + 1);
  }
}
