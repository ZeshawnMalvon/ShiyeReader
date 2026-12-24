import { BookStore } from '../common/BookStore';
import { SourceManager } from '../components/SourceManager';
import { defaultReaderSettings, ReaderSettings } from '../model/Book';

@Component
export struct SettingsPage {
  @State subPage: string = 'none'; // none | sources | reading | preferences
  @State settings: ReaderSettings = defaultReaderSettings();
  @State prefMessage: string = '';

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
      } else {
        this.subHeader('偏好设置')
        Scroll() {
          this.preferenceSettings()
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
