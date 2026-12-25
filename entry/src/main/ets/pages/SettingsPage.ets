import { BusinessError, pasteboard } from '@kit.BasicServicesKit';
import { BookStore } from '../common/BookStore';
import { CrashEntry, CrashLog } from '../common/CrashLog';
import { ImmersiveWindow } from '../common/ImmersiveWindow';
import { SourceManager } from '../components/SourceManager';
import { defaultReaderSettings, ReaderSettings } from '../model/Book';

@Component
export struct SettingsPage {
  @State subPage: string = 'none'; // none | sources | reading | preferences | crash
  @State settings: ReaderSettings = defaultReaderSettings();
  @State prefMessage: string = '';
  @State crashEntries: CrashEntry[] = [];
  @State crashMessage: string = '';
  @State crashExpanded: number = -1;
  // 全局外观模式：跟随系统 / 浅色 / 深色，由 ImmersiveWindow 写入
  @StorageProp('themeMode') themeMode: string = 'system';

  aboutToAppear(): void {
    this.loadSettings();
  }

  private async loadSettings(): Promise<void> {
    this.settings = await BookStore.getSettings();
    // 外观以全局状态为准：模式与当前一致时只同步实际明暗，不一致时按保存的模式重新应用
    if (this.settings.themeMode !== this.themeMode) {
      ImmersiveWindow.applyAppearance(this.settings.themeMode);
    }
    this.settings.themeMode = this.themeMode;
    this.settings.nightMode = AppStorage.get<boolean>('appNight') ?? false;
  }

  private refreshSettings(): void {
    const next: ReaderSettings = {
      fontSize: this.settings.fontSize,
      lineHeight: this.settings.lineHeight,
      nightMode: this.settings.nightMode,
      themeMode: this.settings.themeMode,
      flipMode: this.settings.flipMode,
      themeColor: this.settings.themeColor,
      fontColor: this.settings.fontColor
    };
    this.settings = next;
  }

  /** 全局外观：跟随系统 / 浅色 / 深色，整个应用一起切换；跟随系统时随系统深浅色实时变化 */
  private async applyAppearance(mode: string): Promise<void> {
    if (mode === this.themeMode) {
      return;
    }
    this.settings.themeMode = mode;
    const night: boolean = ImmersiveWindow.applyAppearance(mode);
    this.settings.nightMode = night;
    this.settings.themeColor = night ? '#1C1C1E' : '#FFFFFF';
    this.settings.fontColor = night ? '#C8C6C0' : '#24221F';
    await BookStore.saveSettings(this.settings);
    this.refreshSettings();
  }

  private async updateFontSize(delta: number): Promise<void> {
    const next: number = Math.min(30, Math.max(12, this.settings.fontSize + delta));
    this.settings.fontSize = next;
    await BookStore.saveSettings(this.settings);
    this.refreshSettings();
  }

  private async updateLineHeight(delta: number): Promise<void> {
    const next: number = Math.min(2.6, Math.max(1.2, Math.round((this.settings.lineHeight + delta) * 100) / 100));
    if (next === this.settings.lineHeight) {
      return;
    }
    this.settings.lineHeight = next;
    await BookStore.saveSettings(this.settings);
    this.refreshSettings();
  }

  private async updateFlipMode(mode: string): Promise<void> {
    this.settings.flipMode = mode;
    await BookStore.saveSettings(this.settings);
    this.refreshSettings();
  }

  private async resetSettings(): Promise<void> {
    this.settings = defaultReaderSettings();
    this.settings.nightMode = ImmersiveWindow.applyAppearance(this.settings.themeMode);
    await BookStore.saveSettings(this.settings);
    this.prefMessage = '已恢复默认阅读设置';
  }

  private loadCrashLog(): void {
    this.crashEntries = CrashLog.list();
    this.crashMessage = '';
    this.crashExpanded = -1;
  }

  private copyCrashLog(): void {
    if (this.crashEntries.length === 0) {
      return;
    }
    try {
      const text: string = CrashLog.toText(this.crashEntries);
      const data: pasteboard.PasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      pasteboard.getSystemPasteboard().setData(data).then(() => {
        this.crashMessage = `已复制 ${this.crashEntries.length} 条日志到剪贴板`;
      }).catch((err: BusinessError) => {
        this.crashMessage = '复制失败';
      });
    } catch (err) {
      this.crashMessage = '复制失败';
    }
  }

  private clearCrashLog(): void {
    CrashLog.clear();
    this.loadCrashLog();
    this.crashMessage = '已清空崩溃日志';
  }

  private async clearCache(): Promise<void> {
    try {
      const count: number = await BookStore.clearOnlineChapterCache();
      this.prefMessage = count > 0 ? `已清理 ${count} 个在线章节缓存` : '当前没有在线章节缓存';
    } catch (err) {
      this.prefMessage = '清理缓存失败';
    }
  }

  /** 全应用外观：默认跟随系统深浅色，也可固定浅色或深色；书架、发现、设置、阅读页一起切换 */
  @Builder
  themeCard(): void {
    Column({ space: 12 }) {
      Column({ space: 4 }) {
        Text('外观')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
        Text('默认跟随系统深色模式实时切换；也可固定为浅色或深色')
          .fontSize(11)
          .fontColor($r('app.color.text_secondary'))
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)

      Row({ space: 8 }) {
        this.themeOption('跟随系统', 'system')
        this.themeOption('浅色', 'light')
        this.themeOption('深色', 'dark')
      }
      .width('100%')
    }
    .width('100%')
    .padding(16)
    .borderRadius(10)
    .backgroundColor($r('app.color.surface'))
  }

  @Builder
  themeOption(label: string, mode: string): void {
    Button(label)
      .layoutWeight(1)
      .height(34)
      .fontSize(13)
      .backgroundColor(this.themeMode === mode ? $r('app.color.primary') : $r('app.color.divider'))
      .fontColor(this.themeMode === mode ? $r('app.color.on_primary') : $r('app.color.text_primary'))
      .onClick(() => {
        this.applyAppearance(mode);
      })
  }

  @Builder
  entryItem(title: string, desc: string, target: string): void {
    Row() {
      Column({ space: 4 }) {
        Text(title)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
        Text(desc)
          .fontSize(11)
          .fontColor($r('app.color.text_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Text('›')
        .fontSize(22)
        .fontColor($r('app.color.text_secondary'))
    }
    .width('100%')
    .padding(16)
    .borderRadius(10)
    .backgroundColor($r('app.color.surface'))
    .onClick(() => {
      this.subPage = target;
      if (target === 'crash') {
        this.loadCrashLog();
      }
    })
  }

  @Builder
  subHeader(title: string): void {
    Row({ space: 12 }) {
      Button('< 设置')
        .fontSize(13)
        .height(32)
        .padding({ left: 10, right: 10 })
        .backgroundColor($r('app.color.divider'))
        .fontColor($r('app.color.text_primary'))
        .onClick(() => {
          this.subPage = 'none';
        })
      Text(title)
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 18, bottom: 12 })
  }

  @Builder
  readingSettings(): void {
    Column({ space: 12 }) {
      Column({ space: 10 }) {
        Text('默认阅读字号')
          .fontSize(14)
          .fontColor($r('app.color.text_secondary'))
        Row() {
          Button('-')
            .width(40)
            .height(36)
            .backgroundColor($r('app.color.divider'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => {
              this.updateFontSize(-1);
            })
          Text(`${this.settings.fontSize} px`)
            .fontSize(16)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .fontColor($r('app.color.text_primary'))
          Button('+')
            .width(40)
            .height(36)
            .backgroundColor($r('app.color.divider'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => {
              this.updateFontSize(1);
            })
        }
        .width('100%')
      }
      .width('100%')
      .padding(16)
      .borderRadius(10)
      .backgroundColor($r('app.color.surface'))

      Column({ space: 10 }) {
        Text('默认行距')
          .fontSize(14)
          .fontColor($r('app.color.text_secondary'))
        Row({ space: 10 }) {
          Button('-')
            .width(40)
            .height(36)
            .backgroundColor($r('app.color.divider'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => {
              this.updateLineHeight(-0.05);
            })
          Text(this.settings.lineHeight.toFixed(2))
            .fontSize(16)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .fontColor($r('app.color.text_primary'))
          Button('+')
            .width(40)
            .height(36)
            .backgroundColor($r('app.color.divider'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => {
              this.updateLineHeight(0.05);
            })
        }
        .width('100%')
      }
      .width('100%')
      .padding(16)
      .borderRadius(10)
      .backgroundColor($r('app.color.surface'))

      Column({ space: 10 }) {
        Text('翻页方式')
          .fontSize(14)
          .fontColor($r('app.color.text_secondary'))
        Row({ space: 10 }) {
          Button('仿真翻页')
            .layoutWeight(1)
            .height(36)
            .fontSize(13)
            .backgroundColor(this.settings.flipMode === '0' ? $r('app.color.primary') : $r('app.color.divider'))
            .fontColor(this.settings.flipMode === '0' ? $r('app.color.on_primary') : $r('app.color.text_primary'))
            .onClick(() => {
              this.updateFlipMode('0');
            })
          Button('横滑翻页')
            .layoutWeight(1)
            .height(36)
            .fontSize(13)
            .backgroundColor(this.settings.flipMode === '1' ? $r('app.color.primary') : $r('app.color.divider'))
            .fontColor(this.settings.flipMode === '1' ? $r('app.color.on_primary') : $r('app.color.text_primary'))
            .onClick(() => {
              this.updateFlipMode('1');
            })
          Button('滚动')
            .layoutWeight(1)
            .height(36)
            .fontSize(13)
            .backgroundColor(this.settings.flipMode === '2' ? $r('app.color.primary') : $r('app.color.divider'))
            .fontColor(this.settings.flipMode === '2' ? $r('app.color.on_primary') : $r('app.color.text_primary'))
            .onClick(() => {
              this.updateFlipMode('2');
            })
        }
        .width('100%')
      }
      .width('100%')
      .padding(16)
      .borderRadius(10)
      .backgroundColor($r('app.color.surface'))

      Text('阅读页菜单中也可调整字号、行距与翻页方式，修改后会保存为默认值；外观（跟随系统/浅色/深色）在设置首页切换。')
        .fontSize(11)
        .fontColor($r('app.color.text_secondary'))
        .padding({ left: 4, right: 4, bottom: 24 })
    }
    .padding({ left: 20, right: 20 })
  }

  @Builder
  preferenceSettings(): void {
    Column({ space: 12 }) {
      if (this.prefMessage.length > 0) {
        Text(this.prefMessage)
          .fontSize(12)
          .fontColor($r('app.color.accent'))
          .alignSelf(ItemAlign.Start)
      }

      Column({ space: 6 }) {
        Text('清除在线章节缓存')
          .fontSize(15)
          .fontColor($r('app.color.text_primary'))
        Text('删除已抓取的在线章节正文，下次阅读时重新从书源获取，不影响书架和阅读进度')
          .fontSize(11)
          .fontColor($r('app.color.text_secondary'))
        Button('清理缓存')
          .fontSize(13)
          .height(34)
          .margin({ top: 6 })
          .backgroundColor($r('app.color.primary'))
          .onClick(() => {
            this.clearCache();
          })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding(16)
      .borderRadius(10)
      .backgroundColor($r('app.color.surface'))

      Column({ space: 6 }) {
        Text('恢复默认阅读设置')
          .fontSize(15)
          .fontColor($r('app.color.text_primary'))
        Text('将字号、行距、翻页方式和外观重置为初始值')
          .fontSize(11)
          .fontColor($r('app.color.text_secondary'))
        Button('恢复默认')
          .fontSize(13)
          .height(34)
          .margin({ top: 6 })
          .backgroundColor($r('app.color.divider'))
          .fontColor($r('app.color.text_primary'))
          .onClick(() => {
            this.resetSettings();
          })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding(16)
      .borderRadius(10)
      .backgroundColor($r('app.color.surface'))

      Column({ space: 8 }) {
        Text('关于「拾页」')
          .fontSize(15)
          .fontColor($r('app.color.text_primary'))
        Text('本地书籍基于华为 Reader Kit 排版；在线书源兼容 Legado（阅读 3.0）声明式规则，不执行外部脚本。外观采用 HarmonyOS 沉浸光感。')
          .fontSize(11)
          .fontColor($r('app.color.text_secondary'))
        Text('请仅导入有合法授权的内容源，注意版权与上架合规。')
          .fontSize(11)
          .fontColor($r('app.color.accent'))
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding(16)
      .borderRadius(10)
      .backgroundColor($r('app.color.surface'))
      .margin({ bottom: 24 })
    }
    .padding({ left: 20, right: 20 })
  }

  @Builder
  crashItem(item: CrashEntry, index: number): void {
    Column({ space: 6 }) {
      Row({ space: 8 }) {
        Text(item.source)
          .fontSize(11)
          .fontColor($r('app.color.accent'))
          .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          .borderRadius(4)
          .backgroundColor($r('app.color.divider'))
        Text(item.time)
          .fontSize(11)
          .fontColor($r('app.color.text_secondary'))
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Text(item.message)
        .fontSize(13)
        .fontColor($r('app.color.text_primary'))
        .width('100%')
        .lineHeight(19)

      if (item.stack.length > 0) {
        Text(item.stack)
          .fontSize(11)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .lineHeight(16)
          .maxLines(this.crashExpanded === index ? 60 : 4)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.crashExpanded === index ? '收起堆栈' : '展开堆栈')
          .fontSize(11)
          .fontColor($r('app.color.primary'))
          .onClick(() => {
            this.crashExpanded = this.crashExpanded === index ? -1 : index;
          })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(14)
    .borderRadius(10)
    .backgroundColor($r('app.color.surface'))
  }

  @Builder
  crashLogPage(): void {
    Column({ space: 12 }) {
      Row({ space: 10 }) {
        Button('复制全部')
          .fontSize(13)
          .height(34)
          .backgroundColor($r('app.color.primary'))
          .enabled(this.crashEntries.length > 0)
          .onClick(() => {
            this.copyCrashLog();
          })
        Button('清空')
          .fontSize(13)
          .height(34)
          .backgroundColor($r('app.color.divider'))
          .fontColor($r('app.color.text_primary'))
          .enabled(this.crashEntries.length > 0)
          .onClick(() => {
            this.clearCrashLog();
          })
        Blank()
        Text(`${this.crashEntries.length} 条`)
          .fontSize(12)
          .fontColor($r('app.color.text_secondary'))
      }
      .width('100%')

      if (this.crashMessage.length > 0) {
        Text(this.crashMessage)
          .fontSize(12)
          .fontColor($r('app.color.accent'))
          .alignSelf(ItemAlign.Start)
      }

      if (this.crashEntries.length === 0) {
        Column({ space: 8 }) {
          Text('暂无崩溃日志')
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
          Text('应用捕获到未处理的运行时异常时会自动记录在这里。日志只保存在本机应用沙箱内，不会上传；记录过多时仅保留最近 40 条。')
            .fontSize(11)
            .lineHeight(18)
            .fontColor($r('app.color.text_secondary'))
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding(16)
        .borderRadius(10)
        .backgroundColor($r('app.color.surface'))
      } else {
        ForEach(this.crashEntries, (item: CrashEntry, index: number) => {
          this.crashItem(item, index)
        }, (item: CrashEntry, index: number) => `${item.time}-${index}-${item.message}`)
      }

      Text('「应用崩溃」来自系统异常回调，若进程被直接终止（如原生崩溃）可能来不及写入记录；「启动失败」来自初始化阶段的显式捕获。')
        .fontSize(11)
        .lineHeight(17)
        .fontColor($r('app.color.text_secondary'))
        .padding({ left: 4, right: 4, bottom: 24 })
    }
    .padding({ left: 20, right: 20 })
  }

  build() {
    Column() {
      if (this.subPage === 'none') {
        Text('设置')
          .fontSize(26)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
          .width('100%')
          .padding({ left: 20, top: 18, bottom: 16 })

        Column() {
          this.themeCard()
        }
        .padding({ left: 20, right: 20, bottom: 12 })

        Scroll() {
          Column({ space: 12 }) {
            this.entryItem('书源管理', '导入 Legado 书源、启停与规则兼容性说明', 'sources')
            this.entryItem('阅读设置', '默认字号、行距与翻页方式', 'reading')
            this.entryItem('偏好设置', '缓存清理、恢复默认与关于', 'preferences')
            this.entryItem('崩溃日志', '查看捕获到的运行时异常与堆栈，便于排查闪退', 'crash')
          }
          .padding({ left: 20, right: 20, bottom: 24 })
        }
        .layoutWeight(1)
        .width('100%')
      } else if (this.subPage === 'sources') {
        this.subHeader('书源管理')
        SourceManager()
          .layoutWeight(1)
      } else if (this.subPage === 'reading') {
        this.subHeader('阅读设置')
        Scroll() {
          this.readingSettings()
        }
        .layoutWeight(1)
        .width('100%')
      } else if (this.subPage === 'preferences') {
        this.subHeader('偏好设置')
        Scroll() {
          this.preferenceSettings()
        }
        .layoutWeight(1)
        .width('100%')
      } else {
        this.subHeader('崩溃日志')
        Scroll() {
          this.crashLogPage()
        }
        .layoutWeight(1)
        .width('100%')
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.main_bg'))
  }
}
