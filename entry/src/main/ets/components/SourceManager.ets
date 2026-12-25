import { BookStore } from '../common/BookStore';
import { SourceEngine } from '../common/SourceEngine';
import { GuangyuAdapter } from '../common/GuangyuAdapter';
import {
  BookSource, createBookId, SourceCheckResult, SourceCheckState,
  SourceImportResult, withCheckState
} from '../model/Book';

/** 书源管理组件：供「书源」Tab 与「设置 > 书源管理」共用 */
@Component
export struct SourceManager {
  @State sources: BookSource[] = [];
  @State showAddDialog: boolean = false;
  @State isImportingFile: boolean = false;
  @State sourceJson: string = '';
  @State message: string = '';
  @State testKeyword: string = '我';
  @State checkingId: string = '';
  @State checkingAll: boolean = false;
  @State isLoading: boolean = true;
  @State checkSummary: string = '';
  @State checkAllOk: boolean = false;
  @State checkProgress: string = '';
  @State checkReport: string = '';
  @State gyLoggedIn: boolean = false;
  @State gyPanelOpen: boolean = false;
  @State gyEmail: string = '';
  @State gyPassword: string = '';
  @State gyBusy: boolean = false;
  @State gyMsg: string = '';

  aboutToAppear(): void {
    this.loadSources();
    this.refreshGyState();
  }

  private async refreshGyState(): Promise<void> {
    try {
      this.gyLoggedIn = await GuangyuAdapter.refreshState();
      if (this.gyLoggedIn && this.gyEmail.length === 0) {
        this.gyEmail = GuangyuAdapter.loginEmail();
      }
    } catch (err) {
      this.gyLoggedIn = false;
    }
  }

  private async doGyLogin(): Promise<void> {
    if (this.gyBusy) {
      return;
    }
    this.gyBusy = true;
    this.gyMsg = '';
    try {
      const msg: string = await GuangyuAdapter.login(this.gyEmail, this.gyPassword);
      this.gyLoggedIn = GuangyuAdapter.isLoggedIn();
      this.gyPassword = '';
      this.gyMsg = `✓ ${msg}`;
      this.safeToast(`光遇聚合：${msg}`);
    } catch (err) {
      const m: string = err instanceof Error ? err.message : '登录失败';
      this.gyMsg = `✗ ${m}`;
      this.safeToast(`登录失败：${m}`);
    } finally {
      this.gyBusy = false;
    }
  }

  private async doGyLogout(): Promise<void> {
    if (this.gyBusy) {
      return;
    }
    this.gyBusy = true;
    try {
      await GuangyuAdapter.logout();
      this.gyLoggedIn = false;
      this.gyMsg = '已退出登录';
    } finally {
      this.gyBusy = false;
    }
  }

  private async loadSources(): Promise<void> {
    this.isLoading = true;
    try {
      let list: BookSource[] = await BookStore.getSources();
      if (list.length === 0) {
        list = [SourceManager.sampleSource()];
        await BookStore.saveSources(list);
      }
      this.sources = list;
    } finally {
      this.isLoading = false;
    }
  }

  private static sampleSource(): BookSource {
    return {
      id: createBookId(),
      bookSourceName: '示例书源（Legado 格式模板，请替换）',
      bookSourceUrl: 'https://example.com',
      bookSourceType: 0,
      enabled: false,
      searchUrl: 'https://example.com/api/search?keyword={{key}}',
      ruleSearch: {
        bookList: '$.data.list[*]',
        name: '$.name',
        author: '$.author',
        bookUrl: '$.url'
      },
      ruleBookInfo: {
        tocUrl: ''
      },
      ruleToc: {
        chapterList: '$.data.chapters[*]',
        chapterName: '$.title',
        chapterUrl: '$.url'
      },
      ruleContent: {
        content: '$.data.content'
      }
    };
  }

  private async toggleSource(source: BookSource, enabled: boolean): Promise<void> {
    source.enabled = enabled;
    await BookStore.saveSources(this.sources);
    this.sources = [...this.sources];
  }

  private async removeSource(source: BookSource): Promise<void> {
    this.sources = this.sources.filter((s: BookSource) => s.id !== source.id);
    await BookStore.saveSources(this.sources);
  }

  private openAddDialog(): void {
    this.sourceJson = JSON.stringify(SourceManager.sampleSource(), null, 2);
    this.showAddDialog = true;
  }

  private async importLocalSources(): Promise<void> {
    if (this.isImportingFile) {
      return;
    }
    this.isImportingFile = true;
    try {
      const parsed: BookSource[] = await BookStore.pickAndParseSources();
      if (parsed.length === 0) {
        this.message = '未识别到有效书源：缺少 bookSourceName 或 bookSourceUrl';
        return;
      }
      const result: SourceImportResult = await BookStore.mergeSources(parsed);
      await this.loadSources();
      this.message = `Legado 书源导入完成：新增 ${result.added}，更新 ${result.updated}，跳过 ${result.skipped}` +
        (result.jsSkipped > 0 ? `；其中 ${result.jsSkipped} 个含 JS 规则，暂不支持执行` : '');
    } catch (err) {
      const msg: string = err instanceof Error ? err.message : '导入书源失败';
      if (msg.indexOf('Cancel') < 0 && msg.indexOf('cancel') < 0) {
        this.message = `导入书源失败：${msg}`;
      }
    } finally {
      this.isImportingFile = false;
    }
  }

  private safeToast(text: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: text });
    } catch (err) {
      // Toast 失败不影响校验结果在列表中的展示
    }
  }

  /** 校验状态写入数据源，确保 ForEach  item 重新渲染 */
  private setCheckState(id: string, state: SourceCheckState | undefined): void {
    const updated: BookSource[] = [];
    for (let i: number = 0; i < this.sources.length; i++) {
      const item: BookSource = this.sources[i];
      if (item.id === id) {
        updated.push(withCheckState(item, state));
      } else {
        updated.push(item);
      }
    }
    this.sources = updated;
  }

  private checkButtonText(state: SourceCheckState | undefined): string {
    if (state === undefined) {
      return '校验';
    }
    if (state.checking) {
      return '校验中';
    }
    if (state.result !== undefined) {
      return state.result.ok ? '✓ 通过' : '✗ 失败';
    }
    return '校验';
  }

  private async checkOne(source: BookSource, silent: boolean = false): Promise<SourceCheckResult> {
    this.checkingId = source.id;
    this.setCheckState(source.id, { checking: true });
    let result: SourceCheckResult;
    try {
      const keyword: string = this.testKeyword.trim().length > 0 ? this.testKeyword.trim() : '我';
      result = await SourceEngine.validate(source, keyword);
    } catch (err) {
      const msg: string = err instanceof Error ? err.message : '校验异常';
      result = { ok: false, stage: 'config', detail: `校验异常：${msg}` };
    }
    this.setCheckState(source.id, { checking: false, result: result });
    this.checkingId = '';
    if (!silent) {
      this.checkReport = `${result.ok ? '✓ 校验通过' : '✗ 校验失败'}[${result.stage}]：${source.bookSourceName ?? '未命名书源'} — ${result.detail}`;
      this.safeToast(`${result.ok ? '✓ 校验通过' : '✗ 校验失败'}：${result.detail}`);
    }
    return result;
  }

  private async checkAll(): Promise<void> {
    if (this.checkingId.length > 0 || this.checkingAll || this.sources.length === 0) {
      return;
    }
    this.checkingAll = true;
    this.checkSummary = '';
    this.checkAllOk = false;
    this.checkProgress = `0/${this.sources.length}`;
    this.checkReport = '';
    this.message = '';
    let passed: number = 0;
    const lines: string[] = [];
    for (let i: number = 0; i < this.sources.length; i++) {
      const source: BookSource = this.sources[i];
      this.checkProgress = `${i + 1}/${this.sources.length}`;
      const result: SourceCheckResult = await this.checkOne(source, true);
      if (result.ok) {
        passed++;
      }
      lines.push(`${result.ok ? '✓ 通过' : '✗ 失败'} ${source.bookSourceName ?? '未命名书源'}[${result.stage}]：${result.detail}`);
      this.checkReport = lines.join('\n');
      this.checkSummary = `${passed}/${i + 1} 通过`;
    }
    this.checkAllOk = passed === this.sources.length;
    this.checkSummary = `${this.checkAllOk ? '✓' : '✗'} ${passed}/${this.sources.length} 通过`;
    this.checkProgress = '';
    this.message = `校验完成：${passed}/${this.sources.length} 个可用`;
    this.checkingAll = false;
    this.safeToast(`书源校验完成：${passed}/${this.sources.length} 个可用`);
  }

  private async saveSourceFromJson(): Promise<void> {
    try {
      const parsed: BookSource[] = BookStore.parseSources(this.sourceJson);
      if (parsed.length === 0) {
        this.message = '书源配置缺少必要字段';
        return;
      }
      const result: SourceImportResult = await BookStore.mergeSources(parsed);
      await this.loadSources();
      this.showAddDialog = false;
      this.message = `已保存 ${result.added} 个书源（更新 ${result.updated} 个）` +
        (result.jsSkipped > 0 ? `；含 JS 规则的书源暂不支持执行` : '');
    } catch (err) {
      this.message = err instanceof Error ? err.message : '书源 JSON 格式不正确';
    }
  }

  build() {
    Stack() {
      Scroll() {
        Column({ space: 10 }) {
          if (this.isLoading) {
            Text('正在加载书源...')
              .fontSize(14)
              .fontColor($r('app.color.text_secondary'))
              .margin({ top: 40 })
          } else {
          if (this.gyPanelOpen) {
            Column({ space: 8 }) {
              Text('光遇聚合账号登录')
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text_primary'))
              TextInput({ text: this.gyEmail, placeholder: '邮箱' })
                .height(36)
                .fontSize(12)
                .backgroundColor($r('app.color.main_bg'))
                .onChange((v: string) => {
                  this.gyEmail = v;
                })
              TextInput({ text: this.gyPassword, placeholder: '密码' })
                .type(InputType.Password)
                .height(36)
                .fontSize(12)
                .backgroundColor($r('app.color.main_bg'))
                .onChange((v: string) => {
                  this.gyPassword = v;
                })
              if (this.gyMsg.length > 0) {
                Text(this.gyMsg)
                  .fontSize(11)
                  .fontColor($r('app.color.text_secondary'))
                  .alignSelf(ItemAlign.Start)
              }
              Row({ space: 8 }) {
                Button(this.gyBusy ? '处理中...' : '登录')
                  .layoutWeight(1)
                  .height(34)
                  .fontSize(12)
                  .backgroundColor($r('app.color.primary'))
                  .enabled(!this.gyBusy)
                  .onClick(() => {
                    this.doGyLogin();
                  })
                if (this.gyLoggedIn) {
                  Button('退出登录')
                    .layoutWeight(1)
                    .height(34)
                    .fontSize(12)
                    .backgroundColor($r('app.color.accent'))
                    .enabled(!this.gyBusy)
                    .onClick(() => {
                      this.doGyLogout();
                    })
                }
                Button('关闭')
                  .layoutWeight(1)
                  .height(34)
                  .fontSize(12)
                  .backgroundColor($r('app.color.divider'))
                  .fontColor($r('app.color.text_primary'))
                  .onClick(() => {
                    this.gyPanelOpen = false;
                  })
              }
              .width('100%')
            }
            .width('100%')
            .padding(12)
            .borderRadius(8)
            .backgroundColor($r('app.color.surface'))
          }
          if (this.message.length > 0) {
            Text(this.message)
              .fontSize(12)
              .fontColor($r('app.color.accent'))
              .alignSelf(ItemAlign.Start)
          }

          Row({ space: 8 }) {
            TextInput({ text: this.testKeyword, placeholder: '校验关键词' })
              .layoutWeight(1)
              .height(34)
              .fontSize(12)
              .backgroundColor($r('app.color.surface'))
              .onChange((value: string) => {
                this.testKeyword = value;
              })
            Button(this.checkingAll ? `校验中 ${this.checkProgress}` :
              (this.checkSummary.length > 0 ? `校验全部 · ${this.checkSummary}` : '校验全部'))
              .fontSize(12)
              .height(34)
              .padding({ left: 10, right: 10 })
              .backgroundColor(this.checkSummary.length > 0 && !this.checkingAll
                ? (this.checkAllOk ? $r('app.color.success') : $r('app.color.accent'))
                : $r('app.color.primary'))
              .fontColor($r('app.color.on_primary'))
              .enabled(!this.checkingAll && this.checkingId.length === 0 && this.sources.length > 0)
              .onClick(() => {
                this.checkAll();
              })
          }
          .width('100%')

          // 校验明细放在 ForEach 之外，独立于列表项刷新，确保成功/失败一定可见
          if (this.checkReport.length > 0) {
            Text(this.checkReport)
              .fontSize(11)
              .fontColor($r('app.color.text_primary'))
              .alignSelf(ItemAlign.Start)
              .width('100%')
              .padding(8)
              .borderRadius(6)
              .backgroundColor($r('app.color.main_bg'))
          }

          ForEach(this.sources, (source: BookSource) => {
            Column({ space: 8 }) {
              Row({ space: 8 }) {
                Column({ space: 4 }) {
                  Text(source.bookSourceName ?? '未命名书源')
                    .fontSize(14)
                    .fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.text_primary'))
                  Text(source.bookSourceUrl ?? '')
                    .fontSize(11)
                    .fontColor($r('app.color.text_secondary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)

                if (GuangyuAdapter.isGuangyu(source)) {
                  Text('直连适配')
                    .fontSize(10)
                    .fontColor($r('app.color.success'))
                } else if (BookStore.hasUnsupportedJs(source)) {
                  Text('含JS')
                    .fontSize(10)
                    .fontColor($r('app.color.accent'))
                }

                Button(this.checkButtonText(source.checkState))
                  .fontSize(11)
                  .height(28)
                  .padding({ left: 8, right: 8 })
                  .backgroundColor(source.checkState?.result?.ok === true
                    ? $r('app.color.success')
                    : (source.checkState?.result !== undefined
                      ? $r('app.color.accent') : $r('app.color.divider')))
                  .fontColor(source.checkState?.result !== undefined
                    ? $r('app.color.on_primary') : $r('app.color.text_primary'))
                  .enabled(this.checkingId.length === 0)
                  .onClick(() => {
                    this.checkOne(source);
                  })

                Toggle({ type: ToggleType.Switch, isOn: source.enabled === true })
                  .onChange((isOn: boolean) => {
                    this.toggleSource(source, isOn);
                  })

                Button('删除')
                  .fontSize(11)
                  .height(28)
                  .backgroundColor('transparent')
                  .fontColor($r('app.color.accent'))
                  .onClick(() => {
                    this.removeSource(source);
                  })
              }
              .width('100%')

              if (GuangyuAdapter.isGuangyu(source)) {
                Row({ space: 8 }) {
                  Text(this.gyLoggedIn
                    ? `已登录${GuangyuAdapter.loginEmail().length > 0 ? '：' + GuangyuAdapter.loginEmail() : ''}`
                    : '未登录：搜索与阅读可匿名使用，书架同步需登录')
                    .fontSize(11)
                    .fontColor(this.gyLoggedIn ? $r('app.color.success') : $r('app.color.text_secondary'))
                    .layoutWeight(1)
                  Button(this.gyLoggedIn ? '账号' : '去登录')
                    .fontSize(11)
                    .height(26)
                    .padding({ left: 8, right: 8 })
                    .backgroundColor($r('app.color.primary'))
                    .onClick(() => {
                      this.gyPanelOpen = !this.gyPanelOpen;
                    })
                }
                .width('100%')
              }

              if (source.checkState?.checking === true) {
                Text('正在校验：搜索 → 目录 → 正文...')
                  .fontSize(11)
                  .fontColor($r('app.color.text_secondary'))
                  .alignSelf(ItemAlign.Start)
              }

              if (source.checkState?.result !== undefined) {
                Column({ space: 3 }) {
                  Text(source.checkState?.result?.ok === true ? '✓ 校验通过' : '✗ 校验失败')
                    .fontSize(12)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(source.checkState?.result?.ok === true ? $r('app.color.success') : $r('app.color.accent'))
                  Text(source.checkState?.result?.detail ?? '')
                    .fontSize(11)
                    .fontColor($r('app.color.text_secondary'))
                    .alignSelf(ItemAlign.Start)
                }
                .width('100%')
                .alignItems(HorizontalAlign.Start)
                .padding(8)
                .borderRadius(6)
                .backgroundColor($r('app.color.main_bg'))
              }
            }
            .width('100%')
            .padding(12)
            .borderRadius(8)
            .backgroundColor($r('app.color.surface'))
          }, (source: BookSource) => `${source.id}|${source.checkState === undefined ? 'none' :
            (source.checkState.checking ? 'ing' :
              (source.checkState.result === undefined ? 'none' :
                (source.checkState.result.ok ? 'ok' : 'fail')))}|${source.checkState?.result?.detail ?? ''}`)

          Row({ space: 10 }) {
            Button(this.isImportingFile ? '导入中...' : '本地文件导入')
              .layoutWeight(1)
              .backgroundColor($r('app.color.primary'))
              .enabled(!this.isImportingFile)
              .onClick(() => {
                this.importLocalSources();
              })
            Button('添加（Legado JSON）')
              .layoutWeight(1)
              .backgroundColor($r('app.color.primary'))
              .onClick(() => {
                this.openAddDialog();
              })
          }
          .width('100%')
          .margin({ top: 8 })

          Text('「校验」按 搜索 → 目录 → 正文 逐级实测，结果会标注失败阶段（config / search / catalog / content），并提示具体规则字段。兼容 Legado（阅读 3.0）书源格式：bookSourceName / bookSourceUrl / ruleSearch / ruleToc / ruleContent，支持单个对象、数组或 { "sources": [...] } 的 .json / .txt 文件；规则支持 JSOUP 默认规则（class. / tag. / id. / children）、@css:、XPath、JSONPath、AllInOne 正则、##替换、&&/||/%%、{{}} 表达式与 URL 请求选项。注意：Legado 原版用 Rhino 执行 @js: / <js> / jsLib / webJs 脚本，鸿蒙端 ArkTS 不允许动态脚本，含 JS 规则的书源会标记「含JS」并在校验结果中明确指出，这部分无法与原版对齐；「光遇聚合」系列聚合书源已内置直连适配（标记「直连适配」），直接对接其服务端接口并支持账号登录，无需脚本引擎。请仅添加合法授权的内容源，注意版权与上架合规。')
            .fontSize(11)
            .fontColor($r('app.color.text_secondary'))
            .padding({ top: 12, bottom: 24 })
          }
        }
        .padding({ left: 20, right: 20 })
      }
      .width('100%')
      .height('100%')

      if (this.showAddDialog) {
        Column({ space: 12 }) {
          Text('添加 / 编辑书源')
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
          TextArea({ text: this.sourceJson })
            .width('100%')
            .height(360)
            .fontSize(11)
            .backgroundColor($r('app.color.main_bg'))
            .onChange((value: string) => {
              this.sourceJson = value;
            })
          Row({ space: 12 }) {
            Button('取消')
              .layoutWeight(1)
              .backgroundColor($r('app.color.divider'))
              .fontColor($r('app.color.text_primary'))
              .onClick(() => {
                this.showAddDialog = false;
              })
            Button('保存')
              .layoutWeight(1)
              .backgroundColor($r('app.color.primary'))
              .onClick(() => {
                this.saveSourceFromJson();
              })
          }
          .width('100%')
        }
        .width('88%')
        .padding(18)
        .borderRadius(12)
        .backgroundColor($r('app.color.surface'))
        .shadow({ radius: 20, color: 'rgba(0,0,0,0.18)', offsetX: 0, offsetY: 4 })
      }
    }
    .width('100%')
    .height('100%')
    .alignContent(Alignment.Center)
  }
}
