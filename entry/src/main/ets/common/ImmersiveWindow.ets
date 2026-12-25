import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { display, window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG: string = 'ShiyueImmersive';

export const THEME_SYSTEM: string = 'system';
export const THEME_LIGHT: string = 'light';
export const THEME_DARK: string = 'dark';

/**
 * 状态栏与底部小白条的全局沉浸管理，同时统管全应用日/夜外观：
 * 1. 窗口全屏布局，内容可延伸到状态栏与手势导航区
 * 2. 外观支持「跟随系统 / 浅色 / 深色」：跟随系统时不锁定应用色彩模式，系统切深色应用实时跟随
 * 3. 状态栏 / 导航栏背景透明，内容色随明暗切换
 * 4. 实时测量状态栏和小白条高度（vp）写入 AppStorage，供页面避让内容
 */
export class ImmersiveWindow {
  private static mainWindow: window.Window | null = null;
  private static appContext: common.ApplicationContext | null = null;
  /** 最近一次已知的系统深浅色状态（来自启动配置与 onConfigurationUpdate 回调） */
  private static systemDarkHint: boolean = false;

  /** mode: 'system' | 'light' | 'dark'；night 为按该模式解析出的实际明暗 */
  static async init(stage: window.WindowStage, context: common.Context, mode: string, night: boolean): Promise<void> {
    try {
      ImmersiveWindow.appContext = context.getApplicationContext();
      // 先按保存的外观模式写好全局状态并切到对应色彩模式，再创建窗口内容：沉浸材质/弹窗首帧即为正确明暗
      AppStorage.setOrCreate('themeMode', mode);
      AppStorage.setOrCreate('appNight', night);
      if (mode === THEME_SYSTEM) {
        ImmersiveWindow.systemDarkHint = night;
      }
      ImmersiveWindow.applyColorMode(mode);
      const win: window.Window = stage.getMainWindowSync();
      ImmersiveWindow.mainWindow = win;
      await win.setWindowLayoutFullScreen(true);
      await ImmersiveWindow.applyBackground(win, night);
      await ImmersiveWindow.applySystemBar(win, night);
      ImmersiveWindow.syncAvoidArea(win);
      win.on('avoidAreaChange', (options: window.AvoidAreaOptions) => {
        if (options.type === window.AvoidAreaType.TYPE_SYSTEM ||
            options.type === window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR) {
          ImmersiveWindow.syncAvoidArea(win);
        }
      });
    } catch (err) {
      hilog.error(0x0000, TAG, 'init failed: %{public}s', JSON.stringify(err));
    }
  }

  /** 按外观模式解析应显示的明暗：固定模式直接给出结果，跟随系统取系统当前深浅色 */
  static resolveNight(mode: string): boolean {
    if (mode === THEME_DARK) {
      return true;
    }
    if (mode === THEME_LIGHT) {
      return false;
    }
    return ImmersiveWindow.systemDarkHint;
  }

  /**
   * 全局外观唯一入口：跟随系统 / 浅色 / 深色，作用于整个应用，不只阅读页。
   * 1. 写入 AppStorage 'themeMode' 与 'appNight'，所有页面订阅同一份状态
   * 2. 跟随系统时把色彩模式交还系统（COLOR_MODE_NOT_SET），资源色与沉浸材质由系统深浅色驱动；
   *    固定模式则显式设 DARK / LIGHT
   * 3. 同步窗口底色与状态栏/导航栏图标颜色
   */
  static applyAppearance(mode: string): boolean {
    const night: boolean = ImmersiveWindow.resolveNight(mode);
    AppStorage.setOrCreate('themeMode', mode);
    AppStorage.setOrCreate('appNight', night);
    ImmersiveWindow.applyColorMode(mode);
    ImmersiveWindow.paintWindow(night);
    // 从固定明暗切回跟随系统时色彩模式刚交还系统，系统会下发最新的 Configuration，
    // EntryAbility.onConfigurationUpdate 收到后按真实系统深浅色校准 appNight
    return night;
  }

  /** 系统深浅色变化（UIAbility.onConfigurationUpdate 调用）：跟随系统模式实时跟随并记下系统状态，固定模式不受影响 */
  static onSystemColorModeChange(systemDark: boolean): void {
    const mode: string = AppStorage.get<string>('themeMode') ?? THEME_SYSTEM;
    if (mode !== THEME_SYSTEM) {
      return;
    }
    ImmersiveWindow.systemDarkHint = systemDark;
    ImmersiveWindow.commitNight(systemDark);
  }

  private static commitNight(night: boolean): void {
    if ((AppStorage.get<boolean>('appNight') ?? false) === night) {
      return;
    }
    AppStorage.setOrCreate('appNight', night);
    ImmersiveWindow.paintWindow(night);
  }

  private static paintWindow(night: boolean): void {
    const win: window.Window | null = ImmersiveWindow.mainWindow;
    if (win !== null) {
      ImmersiveWindow.applyBackground(win, night);
      ImmersiveWindow.applySystemBar(win, night);
    }
  }

  private static applyColorMode(mode: string): void {
    const ctx: common.ApplicationContext | null = ImmersiveWindow.appContext;
    if (ctx === null) {
      return;
    }
    try {
      if (mode === THEME_DARK) {
        ctx.setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
      } else if (mode === THEME_LIGHT) {
        ctx.setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT);
      } else {
        // 交还系统控制，系统深色模式切换时应用资源与系统材质自动跟随
        ctx.setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
      }
    } catch (err) {
      hilog.error(0x0000, TAG, 'applyColorMode failed: %{public}s', JSON.stringify(err));
    }
  }

  private static async applyBackground(win: window.Window, night: boolean): Promise<void> {
    try {
      await win.setWindowBackgroundColor(night ? '#1C1C1E' : '#FFFFFF');
    } catch (err) {
      hilog.error(0x0000, TAG, 'applyBackground failed: %{public}s', JSON.stringify(err));
    }
  }

  private static async applySystemBar(win: window.Window, night: boolean): Promise<void> {
    const contentColor: string = night ? '#E5FFFFFF' : '#24221F';
    try {
      await win.setWindowSystemBarProperties({
        statusBarColor: '#00000000',
        navigationBarColor: '#00000000',
        statusBarContentColor: contentColor,
        navigationBarContentColor: contentColor,
        enableStatusBarAnimation: true,
        enableNavigationBarAnimation: true
      });
    } catch (err) {
      hilog.error(0x0000, TAG, 'applySystemBar failed: %{public}s', JSON.stringify(err));
    }
  }

  private static syncAvoidArea(win: window.Window): void {
    try {
      const density: number = display.getDefaultDisplaySync().densityPixels;
      const sys: window.AvoidArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const nav: window.AvoidArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      const statusVp: number = density > 0 ? Math.max(0, Math.round(sys.topRect.height / density)) : 0;
      const navVp: number = density > 0 ? Math.max(0, Math.round(nav.bottomRect.height / density)) : 0;
      AppStorage.setOrCreate('statusBarVp', statusVp);
      AppStorage.setOrCreate('navIndicatorVp', navVp);
    } catch (err) {
      hilog.error(0x0000, TAG, 'syncAvoidArea failed: %{public}s', JSON.stringify(err));
    }
  }
}
