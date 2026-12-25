import { BusinessError, pasteboard } from '@kit.BasicServicesKit';
import { BookStore } from '../common/BookStore';
import { CrashEntry, CrashLog } from '../common/CrashLog';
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

  aboutToAppear(): void {
    this.loadSettings();
  }

  private async loadSettings(): Promise<void> {
    this.settings = await BookStore.getSettings();
  }

  private refreshSettings(): void {
    const next: ReaderSettings = {
      fontSize: this.settings.fontSize,
      lineHeight: this.settings.lineHeight,
      nightMode: this.settings.nightMode,
      flipMode: this.settings.flipMode,
      themeColor: this.settings.themeColor,
      fontColor: this.settings.fontColor
    };
    this.settings = next;
  }

  private async applyTheme(night: boolean): Promise<void> {
    this.settings.nightMode = night;
    this.settings.themeColor = night ? 'rgba(28, 28, 30, 1)' : 'rgba(245, 239, 227, 1)';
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

  private async updateLineHeight(value: number): Promise<void> {
    this.settings.lineHeight = value;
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
          ForEach([1.6, 1.9, 2.2], (value: number) => {
            Button(`${value}`)
              .layoutWeight(1)
              .height(36)
              .fontSize(13)
              .backgroundColor(this.settings.lineHeight === value ? $r('app.color.primary') : $r('app.color.divider'))
              .fontColor(this.settings.lineHeight === value ? '#FFFFFF' : $r('app.color.text_primary'))
              .onClick(() => {
                this.updateLineHeight(value);
              })
          }, (value: number) => `${value}`)
        }
        .width('100%')
      }
      .width('100%')
      .padding(16)
      .borderRadius(10)
      .backgroundColor($r('app.color.surface'))

      Row() {
        Column() {
          Text('夜间模式')
            .fontSize(15)
            .fontColor($r('app.color.text_primary'))
          Text('阅读页默认使用深色背景')
            .fontSize(11)
            .fontColor($r('app.color.text_secondary'))
            .margin({ top: 4 })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.settings.nightMode })
          .onChange((isOn: boolean) => {
            this.applyTheme(isOn);
          })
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
            .fontColor(this.settings.flipMode === '0' ? '#FFFFFF' : $r('app.color.text_primary'))
            .onClick(() => {
              this.updateFlipMode('0');
            })
          Button('横滑翻页')
            .layoutWeight(1)
            .height(36)
            .fontSize(13)
            .backgroundColor(this.settings.flipMode === '1' ? $r('app.color.primary') : $r('app.color.divider'))
            .fontColor(this.settings.flipMode === '1' ? '#FFFFFF' : $r('app.color.text_primary'))
            .onClick(() => {
              this.updateFlipMode('1');
            })
        }
        .width('100%')
      }
      .width('100%')
      .padding(16)
      .borderRadius(10)
      .backgroundColor($r('app.color.surface'))

      Text('阅读页菜单中也可调整字号、行距、翻页与夜间模式，修改后会保存为默认值。')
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
        Text('将字号、行距、翻页方式和夜间模式重置为初始值')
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

        Scroll() {
          Column({ space: 12 }) {
            this.entryItem('书源管理', '导入 Legado 书源、启停与规则兼容性说明', 'sources')
            this.entryItem('阅读设置', '默认字号、行距、夜间模式与翻页方式', 'reading')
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
