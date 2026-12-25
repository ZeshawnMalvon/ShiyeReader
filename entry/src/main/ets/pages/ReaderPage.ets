import { bookParser, readerCore, ReadPageComponent } from '@kit.ReaderKit';
import { common } from '@kit.AbilityKit';
import { display, LengthMetrics, promptAction, uiMaterial } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BookStore } from '../common/BookStore';
import { SourceEngine } from '../common/SourceEngine';
import { LegadoDom } from '../common/LegadoDom';
import { TtsSpeaker, TtsListener } from '../common/TtsSpeaker';
import { ImmersiveWindow } from '../common/ImmersiveWindow';
import { CrashLog } from '../common/CrashLog';
import { ReaderSession } from '../common/ReaderSession';
import { BookItem, BookSource, BookSourceType, ChapterItem, ReaderSettings } from '../model/Book';

const TAG: string = 'ShiyueReader';
let readerPageSeq: number = 0;

/** 阅读主题色统一使用 6 位十六进制：白天底色与 ReaderKit 默认白底一致，避免调整设置时底色跳变 */
const THEME_BG_DAY: string = '#FFFFFF';
const THEME_BG_NIGHT: string = '#1C1C1E';
const THEME_TEXT_DAY: string = '#24221F';
const THEME_TEXT_NIGHT: string = '#C8C6C0';

/** 滚动模式正文的一段文本：省略号单独成段以便抬高到行中线，与分页引擎的居中省略号一致 */
class ScrollSeg {
  text: string;
  raised: boolean;

  constructor(text: string, raised: boolean) {
    this.text = text;
    this.raised = raised;
  }
}

interface SearchHit {
  id: string;
  online: boolean;
  chapterIndex: number;
  spineIndex: number;
  title: string;
  snippet: string;
  domPos: string;
}

interface CatalogMark {
  pos: number;
  title: string;
  href: string;
}

@Entry
@Component
struct ReaderPage {
  private controller: readerCore.ReaderComponentController = ReaderSession.acquire();
  private controllerReady: boolean = false;
  private controllerInited: boolean = ReaderSession.inited;
  private controllerWaiters: Array<() => void> = [];
  private pageShowRegistered: boolean = false;
  private disposed: boolean = false;
  private openGen: number = 0;
  private pageShowTimeoutId: number = -1;
  private lastFilePath: string = '';
  private lastSpineIndex: number = 0;
  private lastDomPos: string = '';
  private readonly seq: number = ++readerPageSeq;

  /** 排版生命周期监控：写入崩溃日志，复现「排版中」后可在设置→崩溃日志中复制排查 */
  private trace(message: string): void {
    CrashLog.record('排版监控', `#${this.seq} ${message}`, '');
  }
  private parser: bookParser.BookParserHandler | null = null;
  private catalog: bookParser.CatalogItem[] = [];
  private spineList: bookParser.SpineItem[] = [];
  private book: BookItem | null = null;
  private settings: ReaderSettings = {
    fontSize: 18,
    lineHeight: 1.9,
    nightMode: false,
    themeMode: 'system',
    flipMode: '0',
    themeColor: '#FFFFFF',
    fontColor: '#24221F'
  };
  private readerSetting: readerCore.ReaderSetting = {
    fontName: '系统字体',
    fontPath: '',
    fontSize: 18,
    fontColor: '#24221F',
    fontWeight: 400,
    lineHeight: 1.9,
    nightMode: false,
    themeColor: '#FFFFFF',
    themeBgImg: '',
    flipMode: '0',
    scaledDensity: display.getDefaultDisplaySync().scaledDensity > 0 ? display.getDefaultDisplaySync().scaledDensity : 1,
    viewPortWidth: display.getDefaultDisplaySync().width,
    viewPortHeight: display.getDefaultDisplaySync().height
  };

  @State isLoading: boolean = true;
  @State bookTitle: string = '';
  @State showMenu: boolean = false;
  @State panelMode: string = 'none';
  @State panelOpen: boolean = false;
  @State errorText: string = '';
  @State onlineChapters: ChapterItem[] = [];
  @State currentChapterIndex: number = 0;
  @State fontSize: number = 18;
  @State lineHeight: number = 1.9;
  // 全局主题状态（应用级夜间模式）：与设置页、书架、发现页共用同一份，不再只在阅读页里局部切换
  @StorageLink('appNight') nightMode: boolean = false;
  @StorageProp('themeMode') themeMode: string = 'system';
  @State flipMode: string = '0';
  @State scrollChapter: number = 0;
  @State scrollText: string = '';
  @State scrollParas: string[] = [];
  @State scrollParaSegs: ScrollSeg[][] = [];
  @State scrollTitle: string = '';
  @State scrollLoading: boolean = false;
  private scrollScroller: Scroller = new Scroller();
  @StorageProp('statusBarVp') statusBarVp: number = 0;
  @StorageProp('navIndicatorVp') navIndicatorVp: number = 0;

  @State searchKeyword: string = '';
  @State searching: boolean = false;
  @State searchDone: boolean = false;
  @State searchStatus: string = '';
  @State searchResults: SearchHit[] = [];
  private searchTimedOut: boolean = false;
  private panelDialogId: number = -1;
  private panelGen: number = 0;

  private speaker: TtsSpeaker | null = null;
  private ttsSpine: number = 0;
  private ttsFlipped: number = 0;
  private ttsCharsPerPage: number = 320;
  private ttsStarting: boolean = false;
  private ttsAdvancing: boolean = false;

  @State ttsActive: boolean = false;
  @State ttsPlaying: boolean = false;
  @State ttsLoading: boolean = false;
  @State ttsSpeed: number = 1.0;
  @State ttsPerson: number = 13;
  @State ttsHint: string = '';
  @State ttsPreview: string = '';
  @State ttsProgress: number = 0;
  @State ttsTotal: number = 0;

  private onPageShowCallback = (data: readerCore.PageDataInfo): void => {
    this.trace(`pageShow state=${data.state} res=${data.resourceIndex} pos=${String(data.startDomPos ?? '').slice(0, 40)} disposed=${this.disposed}`);
    if (this.disposed) {
      return;
    }
    if (data.state === readerCore.PageState.OPEN_BOOK_FAIL) {
      this.clearPageShowTimeout();
      this.isLoading = false;
      this.errorText = '排版失败，请返回后重新进入';
      hilog.error(0x0000, TAG, 'pageShow reported OPEN_BOOK_FAIL');
      return;
    }
    if (data.state === readerCore.PageState.PAGE_ON_SHOW) {
      this.clearPageShowTimeout();
      this.isLoading = false;
      // 滚动模式下进度由滚动阅读器维护，忽略分页引擎回调的页码，避免互相覆盖
      if (this.book && !this.isScrollMode()) {
        this.book.progress.spineIndex = data.resourceIndex;
        this.book.progress.domPos = data.startDomPos;
        this.book.progress.updatedAt = Date.now();
        BookStore.saveBook(this.book).catch(() => {
          hilog.warn(0x0000, TAG, 'save progress failed');
        });
      }
    }
  };

  aboutToAppear(): void {
    ReaderSession.cancelRelease();
    this.trace(`aboutToAppear sessionInited=${ReaderSession.inited}`);
    // 官方时序：pageShow 监听先于 init 注册，且退出时无条件注销
    this.registerPageShowListener();
    this.initReader();
  }

  private registerPageShowListener(): void {
    if (this.pageShowRegistered || this.disposed) {
      return;
    }
    try {
      this.controller.on('pageShow', this.onPageShowCallback);
      this.pageShowRegistered = true;
      this.trace('on pageShow registered');
    } catch (err) {
      this.trace(`on pageShow failed: ${JSON.stringify(err)}`);
      hilog.warn(0x0000, TAG, 'register pageShow failed');
    }
  }

  private unregisterPageShowListener(): void {
    if (!this.pageShowRegistered) {
      return;
    }
    this.pageShowRegistered = false;
    try {
      this.controller.off('pageShow', this.onPageShowCallback);
      this.trace('off pageShow');
    } catch (err) {
      this.trace(`off pageShow failed: ${JSON.stringify(err)}`);
      hilog.warn(0x0000, TAG, 'unregister pageShow failed');
    }
  }

  /** 等待 ReadPageComponent 回调真实 controller，避免 init/startPlay 落在旧实例上导致永久排版中 */
  private waitForController(): Promise<void> {
    if (this.controllerReady || this.disposed) {
      return Promise.resolve();
    }
    return new Promise<void>((resolve: () => void) => {
      this.controllerWaiters.push(resolve);
    });
  }

  private clearPageShowTimeout(): void {
    if (this.pageShowTimeoutId >= 0) {
      clearTimeout(this.pageShowTimeoutId);
      this.pageShowTimeoutId = -1;
    }
  }

  private async initReader(): Promise<void> {
    try {
      const params: Record<string, Object> = this.getUIContext().getRouter().getParams() as Record<string, Object>;
      const bookId: string = String(params['bookId'] ?? '');
      if (bookId.length === 0) {
        this.errorText = '缺少书籍参数';
        this.isLoading = false;
        return;
      }
      const books: BookItem[] = await BookStore.getBooks();
      if (this.disposed) {
        return;
      }
      const book: BookItem | undefined = books.find((item: BookItem) => item.id === bookId);
      if (!book) {
        this.errorText = '书籍不存在或已删除';
        this.isLoading = false;
        return;
      }
      this.book = book;
      this.bookTitle = book.title;
      this.trace(`book=${book.title} fmt=${book.format} src=${book.sourceType} spine=${book.progress.spineIndex} pos=${String(book.progress.domPos ?? '').slice(0, 40)}`);
      this.settings = await BookStore.getSettings();
      if (this.disposed) {
        return;
      }
      this.fontSize = this.settings.fontSize;
      this.lineHeight = this.settings.lineHeight;
      // 外观已是全局状态：启动时已按保存的模式应用，这里只在模式不一致时对齐一次，并同步当前实际明暗
      if (this.settings.themeMode !== this.themeMode) {
        ImmersiveWindow.applyAppearance(this.settings.themeMode);
      }
      this.settings.nightMode = this.nightMode;
      this.flipMode = this.settings.flipMode;
      this.syncReaderSetting();
      await this.loadTtsPrefs();
      if (this.disposed) {
        return;
      }
      this.trace('waitForController start');
      await this.waitForController();
      if (this.disposed) {
        return;
      }
      this.trace(`waitForController done ready=${this.controllerReady}`);

      let filePath: string = book.filePath;
      if (book.sourceType === BookSourceType.ONLINE) {
        filePath = await this.prepareOnlineChapter(book, book.progress.chapterIndex);
        if (this.disposed) {
          return;
        }
        this.onlineChapters = book.chapters;
        this.currentChapterIndex = book.progress.chapterIndex;
      }
      await this.openFile(filePath, book.progress.spineIndex, book.progress.domPos, false);
    } catch (err) {
      if (this.disposed) {
        return;
      }
      const msg: string = err instanceof Error ? err.message : '打开书籍失败';
      this.trace(`initReader error: ${msg}`);
      this.errorText = msg;
      this.isLoading = false;
      hilog.error(0x0000, TAG, 'aboutToAppear failed: %{public}s', msg);
    }
  }

  aboutToDisappear(): void {
    this.trace(`aboutToDisappear ready=${this.controllerReady} inited=${this.controllerInited} loading=${this.isLoading} gen=${this.openGen}`);
    // 先置 disposed，令尚未完成的异步打开流程全部作废，避免污染共享的底层排版引擎
    this.disposed = true;
    this.openGen++;
    this.clearPageShowTimeout();
    this.unregisterPageShowListener();
    const waiters: Array<() => void> = this.controllerWaiters;
    this.controllerWaiters = [];
    for (let i: number = 0; i < waiters.length; i++) {
      waiters[i]();
    }
    // 延迟释放：给正在进行的排版留出时间，快速重进时会取消释放并复用会话
    ReaderSession.scheduleRelease();
    this.controllerReady = false;
    this.controllerInited = false;
    this.parser = null;
    this.catalog = [];
    this.spineList = [];
    if (this.speaker !== null) {
      this.speaker.release();
      this.speaker = null;
    }
  }

  private async loadTtsPrefs(): Promise<void> {
    try {
      const speedRaw: string = await BookStore.getKV('tts_speed', '1.0');
      const speedNum: number = Number(speedRaw);
      if (!isNaN(speedNum) && speedNum >= 0.5 && speedNum <= 2) {
        this.ttsSpeed = Math.round(speedNum * 10) / 10;
      }
      const personRaw: string = await BookStore.getKV('tts_person', '13');
      this.ttsPerson = Number(personRaw) === 21 ? 21 : 13;
    } catch (err) {
      hilog.warn(0x0000, TAG, 'load tts prefs failed');
    }
  }

  private ensureSpeaker(): TtsSpeaker {
    if (this.speaker === null) {
      const listener: TtsListener = {
        onState: (state: string): void => {
          this.ttsPlaying = state === 'playing';
        },
        onProgress: (index: number, total: number, spokenChars: number, preview: string): void => {
          this.ttsProgress = index + 1;
          this.ttsTotal = total;
          this.ttsPreview = preview;
          this.flipForProgress(spokenChars);
        },
        onFinish: (): void => {
          this.onChapterSpoken();
        },
        onError: (message: string): void => {
          this.ttsHint = message;
          this.ttsPlaying = false;
          this.ttsLoading = false;
          this.ttsActive = false;
          this.safeToast(message);
        }
      };
      this.speaker = new TtsSpeaker(listener);
    }
    return this.speaker;
  }

  private computeCharsPerPage(): void {
    const density: number = this.readerSetting.scaledDensity > 0 ? this.readerSetting.scaledDensity : 1;
    const colWidth: number = Math.max(1, this.fontSize * density);
    const lineH: number = Math.max(1, this.fontSize * density * this.lineHeight);
    const cols: number = Math.floor((this.readerSetting.viewPortWidth - 56) / colWidth);
    const lines: number = Math.floor((this.readerSetting.viewPortHeight - 150) / lineH);
    const estimate: number = Math.floor(Math.max(8, cols) * Math.max(5, lines) * 0.9);
    this.ttsCharsPerPage = Math.max(120, estimate);
  }

  private flipForProgress(spokenChars: number): void {
    const targetPage: number = Math.floor(spokenChars / this.ttsCharsPerPage);
    let guard: number = 0;
    while (this.ttsFlipped < targetPage && guard < 4) {
      this.ttsFlipped++;
      guard++;
      try {
        this.controller.flipPage(true);
      } catch (err) {
        hilog.warn(0x0000, TAG, 'flipPage failed');
        break;
      }
    }
  }

  private async chapterSpeechText(spineIndex: number): Promise<string> {
    if (this.parser === null) {
      return '';
    }
    try {
      const raw: string = await this.parser.getSpineItemContent(spineIndex);
      let text: string = raw ?? '';
      if (text.indexOf('<') >= 0 && text.indexOf('>') > 0) {
        text = LegadoDom.stripTags(text);
      }
      return text;
    } catch (err) {
      hilog.warn(0x0000, TAG, 'getSpineItemContent failed');
      return '';
    }
  }

  private async startTts(): Promise<void> {
    if (this.ttsStarting || this.ttsActive || this.isLoading || this.parser === null || this.book === null) {
      return;
    }
    this.ttsStarting = true;
    this.ttsLoading = true;
    this.ttsHint = '';
    try {
      const speaker: TtsSpeaker = this.ensureSpeaker();
      speaker.setSpeed(this.ttsSpeed);
      await speaker.prepare(this.ttsPerson);
      const spineIndex: number = this.book.sourceType === BookSourceType.ONLINE ? 0 : this.book.progress.spineIndex;
      const text: string = await this.chapterSpeechText(spineIndex);
      if (text.trim().length === 0) {
        this.ttsHint = '本章没有可朗读的文字';
        this.ttsLoading = false;
        this.ttsStarting = false;
        return;
      }
      this.computeCharsPerPage();
      this.ttsSpine = spineIndex;
      this.ttsFlipped = 0;
      this.ttsPreview = '';
      this.ttsProgress = 0;
      this.ttsTotal = 0;
      try {
        await this.controller.startPlay(spineIndex, '');
      } catch (err) {
        hilog.warn(0x0000, TAG, 'startPlay at chapter head failed');
      }
      this.ttsActive = true;
      this.ttsLoading = false;
      this.ttsStarting = false;
      await speaker.start(text);
    } catch (err) {
      const msg: string = err instanceof Error ? err.message : '朗读启动失败';
      this.ttsHint = msg;
      this.ttsLoading = false;
      this.ttsStarting = false;
      this.ttsActive = false;
      this.ttsPlaying = false;
      this.safeToast(msg);
    }
  }

  private toggleTts(): void {
    if (!this.ttsActive) {
      this.startTts();
      return;
    }
    const speaker: TtsSpeaker | null = this.speaker;
    if (speaker === null) {
      return;
    }
    if (speaker.isPlaying()) {
      speaker.pause();
    } else {
      speaker.resume();
    }
  }

  private stopTts(): void {
    if (this.speaker !== null) {
      this.speaker.stop();
    }
    this.ttsActive = false;
    this.ttsPlaying = false;
    this.ttsLoading = false;
    this.ttsStarting = false;
    this.ttsAdvancing = false;
    this.ttsPreview = '';
    this.ttsProgress = 0;
    this.ttsTotal = 0;
  }

  private finishTts(reason: string): void {
    this.stopTts();
    this.ttsHint = reason;
    this.safeToast(reason);
  }

  private changeSpeed(delta: number): void {
    const next: number = Math.round(Math.min(2, Math.max(0.5, this.ttsSpeed + delta)) * 10) / 10;
    if (next === this.ttsSpeed) {
      return;
    }
    this.ttsSpeed = next;
    if (this.speaker !== null) {
      this.speaker.setSpeed(next);
    }
    BookStore.setKV('tts_speed', `${next}`).catch(() => {
      hilog.warn(0x0000, TAG, 'save tts speed failed');
    });
  }

  private async changePerson(person: number): Promise<void> {
    if (person === this.ttsPerson) {
      return;
    }
    const prev: number = this.ttsPerson;
    this.ttsPerson = person;
    BookStore.setKV('tts_person', `${person}`).catch(() => {
      hilog.warn(0x0000, TAG, 'save tts person failed');
    });
    const speaker: TtsSpeaker | null = this.speaker;
    if (speaker === null) {
      return;
    }
    this.ttsHint = '';
    try {
      await speaker.setPerson(person);
    } catch (err) {
      const msg: string = err instanceof Error ? err.message : '切换音色失败';
      this.ttsHint = `${msg}，正在尝试下载音色…`;
      const ok: boolean = await TtsSpeaker.downloadVoice(person);
      if (ok) {
        try {
          await speaker.setPerson(person);
          this.ttsHint = '音色下载完成，已切换';
          this.safeToast('音色已切换');
          return;
        } catch (retryErr) {
          hilog.warn(0x0000, TAG, 'setPerson after download failed');
        }
      }
      this.ttsPerson = prev;
      try {
        await speaker.setPerson(prev);
      } catch (backErr) {
        hilog.warn(0x0000, TAG, 'restore person failed');
      }
      this.ttsHint = `${msg}，已保持原音色`;
      this.safeToast(this.ttsHint);
    }
  }

  private async onChapterSpoken(): Promise<void> {
    if (!this.ttsActive || this.book === null || this.ttsAdvancing) {
      return;
    }
    this.ttsAdvancing = true;
    this.ttsLoading = true;
    try {
      const speaker: TtsSpeaker | null = this.speaker;
      if (speaker === null) {
        this.ttsAdvancing = false;
        this.ttsLoading = false;
        return;
      }
      if (this.book.sourceType === BookSourceType.ONLINE) {
        const next: number = this.currentChapterIndex + 1;
        if (next >= this.onlineChapters.length) {
          this.ttsAdvancing = false;
          this.finishTts('已读完最后一章');
          return;
        }
        const filePath: string = await this.prepareOnlineChapter(this.book, next);
        this.book.filePath = filePath;
        this.book.progress.chapterIndex = next;
        this.book.progress.spineIndex = 0;
        this.book.progress.domPos = '';
        this.book.progress.updatedAt = Date.now();
        this.currentChapterIndex = next;
        await BookStore.saveBook(this.book);
        await this.openFile(filePath, 0, '', true);
        const text: string = await this.chapterSpeechText(0);
        this.ttsSpine = 0;
        this.ttsFlipped = 0;
        this.ttsLoading = false;
        this.ttsAdvancing = false;
        if (text.trim().length === 0) {
          this.finishTts('下一章没有可朗读的文字');
          return;
        }
        await speaker.start(text);
        return;
      }
      let next: number = this.ttsSpine + 1;
      let text: string = '';
      while (next < this.spineList.length) {
        await this.controller.startPlay(next, '');
        text = await this.chapterSpeechText(next);
        if (text.trim().length > 0) {
          break;
        }
        next++;
      }
      if (next >= this.spineList.length) {
        this.ttsAdvancing = false;
        this.finishTts('已读完最后一章');
        return;
      }
      this.ttsSpine = next;
      this.ttsFlipped = 0;
      this.ttsLoading = false;
      this.ttsAdvancing = false;
      await speaker.start(text);
    } catch (err) {
      this.ttsAdvancing = false;
      const msg: string = err instanceof Error ? err.message : '切换章节失败';
      this.finishTts(`朗读中断：${msg}`);
    }
  }

  private safeToast(msg: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: msg });
    } catch (err) {
      hilog.warn(0x0000, TAG, 'showToast failed');
    }
  }

  /**
   * 同步排版配置。withTheme=false 时只更新字号/行距/翻页方式，保持主题背景与字体颜色原样，
   * 避免调整行距等排版操作触发 ReaderKit 重绘背景色。
   */
  private syncReaderSetting(withTheme: boolean = true): void {
    this.readerSetting.fontSize = this.fontSize;
    this.readerSetting.lineHeight = this.lineHeight;
    // ReaderKit 只支持 0 仿真 / 1 横滑；滚动模式由应用层 Scroll 阅读视图承载，底层仍用仿真翻页
    this.readerSetting.flipMode = this.flipMode === '2' ? '0' : this.flipMode;
    if (withTheme) {
      this.readerSetting.nightMode = this.nightMode;
      this.readerSetting.themeColor = this.nightMode ? THEME_BG_NIGHT : THEME_BG_DAY;
      this.readerSetting.fontColor = this.nightMode ? THEME_TEXT_NIGHT : THEME_TEXT_DAY;
      this.readerSetting.themeBgImg = '';
    }
  }

  private async openFile(filePath: string, spineIndex: number, domPos: string, reload: boolean): Promise<void> {
    const gen: number = ++this.openGen;
    this.lastFilePath = filePath;
    this.lastSpineIndex = spineIndex;
    this.lastDomPos = domPos;
    this.isLoading = true;
    this.errorText = '';
    this.clearPageShowTimeout();
    this.trace(`openFile start gen=${gen} reload=${reload} spine=${spineIndex} pos=${String(domPos ?? '').slice(0, 40)} file=${filePath.slice(-48)}`);
    try {
      const context: common.UIAbilityContext = BookStore.requireContext();
      if (this.disposed || gen !== this.openGen) {
        this.trace(`openFile abort after context gen=${gen} disposed=${this.disposed}`);
        return;
      }
      if (reload) {
        this.controller.releaseBook();
        this.controllerInited = false;
        ReaderSession.inited = false;
        this.trace('reload: releaseBook');
      }
      if (this.book !== null && this.book.sourceType === BookSourceType.LOCAL && this.book.format === 'txt') {
        await BookStore.ensureTxtUtf8(filePath, this.book.id);
        this.trace('ensureTxtUtf8 done');
      }
      if (this.disposed || gen !== this.openGen) {
        this.trace(`openFile abort after utf8 gen=${gen} disposed=${this.disposed}`);
        return;
      }
      this.trace(`init+handler start inited=${ReaderSession.inited}`);
      const initPromise: Promise<void> = ReaderSession.inited
        ? Promise.resolve()
        : this.controller.init(context).then(() => {
          this.controllerInited = true;
          ReaderSession.inited = true;
        });
      const handlerPromise: Promise<bookParser.BookParserHandler> = bookParser.getDefaultHandler(filePath);
      const result: [bookParser.BookParserHandler, void] = await Promise.all([handlerPromise, initPromise]);
      if (this.disposed || gen !== this.openGen) {
        this.trace(`openFile abort after init+handler gen=${gen} disposed=${this.disposed}`);
        return;
      }
      this.parser = result[0];
      this.catalog = this.parser.getCatalogList();
      this.spineList = this.parser.getSpineList();
      this.syncReaderSetting();
      this.controller.setPageConfig(this.readerSetting);
      this.controller.registerBookParser(this.parser);
      this.trace(`parser registered catalog=${this.catalog.length} spine=${this.spineList.length}`);
      // pageShow 未回调时兜底收起「排版中」，并给出可直接重试的入口，避免永久转圈
      this.pageShowTimeoutId = setTimeout(() => {
        this.pageShowTimeoutId = -1;
        if (this.disposed || gen !== this.openGen || !this.isLoading) {
          return;
        }
        this.isLoading = false;
        this.errorText = '排版超时，可点击重试或返回书架';
        this.trace(`pageShow TIMEOUT gen=${gen}`);
        hilog.warn(0x0000, TAG, 'pageShow timeout, show retry');
      }, 10000);
      this.trace(`startPlay call gen=${gen}`);
      await this.controller.startPlay(spineIndex, domPos);
      this.trace(`startPlay resolved gen=${gen} disposed=${this.disposed} loading=${this.isLoading}`);
      if (this.disposed || gen !== this.openGen) {
        return;
      }
      // 打开时首次 setPageConfig 可能尚未生效，排版启动后再同步一次，确保夜间/主题底色立即正确
      try {
        this.syncReaderSetting();
        this.controller.setPageConfig(this.readerSetting);
      } catch (cfgErr) {
        this.trace(`post-startPlay setPageConfig failed: ${JSON.stringify(cfgErr)}`);
      }
      this.captureLocalCover();
      if (this.isScrollMode()) {
        const scrollIdx: number = (this.book !== null && this.book.sourceType === BookSourceType.ONLINE)
          ? this.currentChapterIndex : spineIndex;
        this.loadScrollChapter(scrollIdx);
      }
    } catch (err) {
      this.clearPageShowTimeout();
      this.trace(`openFile ERROR gen=${gen}: ${JSON.stringify(err)}`);
      if (this.disposed || gen !== this.openGen) {
        return;
      }
      const msg: string = err instanceof Error ? err.message : '排版引擎加载失败';
      this.errorText = msg;
      this.isLoading = false;
      hilog.error(0x0000, TAG, 'openFile failed: %{public}s', msg);
    }
  }

  /** 排版失败或超时后原地重建排版引擎重试，无需退出重进 */
  private retryCurrentBook(): void {
    if (this.disposed || this.lastFilePath.length === 0) {
      return;
    }
    this.openFile(this.lastFilePath, this.lastSpineIndex, this.lastDomPos, true);
  }

  /** 本地 EPUB 等格式的书封由 Reader Kit 解析，首次打开后回填到书架数据 */
  private async captureLocalCover(): Promise<void> {
    if (this.parser === null || this.book === null || this.book.sourceType !== BookSourceType.LOCAL) {
      return;
    }
    try {
      const info: bookParser.BookInfo = this.parser.getBookInfo();
      const cover: string = info !== undefined && info !== null && typeof info.bookCoverImage === 'string'
        ? info.bookCoverImage : '';
      if (cover.length === 0 || this.book.coverUrl === cover) {
        return;
      }
      this.book.coverUrl = cover;
      await BookStore.saveBook(this.book);
      AppStorage.setOrCreate('booksVersion', (AppStorage.get<number>('booksVersion') ?? 0) + 1);
    } catch (err) {
      hilog.warn(0x0000, TAG, 'capture local cover failed');
    }
  }

  private async prepareOnlineChapter(book: BookItem, chapterIndex: number): Promise<string> {
    const sources = await BookStore.getSources();
    const source = sources.find((s: BookSource) => s.id === book.sourceId);
    if (!source) {
      throw new Error('对应的书源已被删除');
    }
    const chapter: ChapterItem | undefined = book.chapters[chapterIndex];
    if (!chapter) {
      throw new Error('章节信息缺失');
    }
    const content: string = await SourceEngine.fetchContent(source, chapter.url);
    return await BookStore.writeChapterCache(book.id, chapterIndex, chapter.title, content);
  }

  private async jumpLocalCatalog(item: bookParser.CatalogItem): Promise<void> {
    if (!this.parser) {
      return;
    }
    if (this.ttsActive) {
      this.stopTts();
    }
    try {
      const domPos: string = this.parser.getDomPosByCatalogHref(item.href || '');
      const resourceFile: string = item.resourceFile || '';
      const matched: bookParser.SpineItem | undefined = this.spineList.find(
        (s: bookParser.SpineItem) => s.href === resourceFile
      );
      const spineIndex: number = matched ? matched.index : 0;
      if (this.isScrollMode()) {
        await this.loadScrollChapter(spineIndex);
        this.closeMenu();
        return;
      }
      await this.controller.startPlay(spineIndex, domPos);
      this.closeMenu();
    } catch (err) {
      hilog.error(0x0000, TAG, 'jump catalog failed');
    }
  }

  private async jumpOnlineChapter(index: number): Promise<void> {
    if (!this.book) {
      return;
    }
    if (this.ttsActive) {
      this.stopTts();
    }
    try {
      const filePath: string = await this.prepareOnlineChapter(this.book, index);
      this.book.filePath = filePath;
      this.book.progress.chapterIndex = index;
      this.book.progress.spineIndex = 0;
      this.book.progress.domPos = '';
      this.book.progress.updatedAt = Date.now();
      this.currentChapterIndex = index;
      await BookStore.saveBook(this.book);
      await this.openFile(filePath, 0, '', true);
      this.closeMenu();
    } catch (err) {
      const msg: string = err instanceof Error ? err.message : '章节加载失败';
      this.safeToast(msg);
    }
  }

  private isScrollMode(): boolean {
    return this.flipMode === '2';
  }

  private scrollChapterCount(): number {
    if (this.book === null) {
      return 0;
    }
    return this.book.sourceType === BookSourceType.ONLINE ? this.book.chapters.length : this.spineList.length;
  }

  /** 切换翻页方式：进入滚动模式时载入当前章节正文，退出时把滚动位置同步回分页引擎 */
  private async setFlipMode(mode: string): Promise<void> {
    if (this.flipMode === mode) {
      return;
    }
    const wasScroll: boolean = this.flipMode === '2';
    this.flipMode = mode;
    this.applySetting();
    if (mode === '2') {
      if (this.book === null) {
        return;
      }
      if (this.ttsActive) {
        this.stopTts();
      }
      const idx: number = this.book.sourceType === BookSourceType.ONLINE
        ? this.currentChapterIndex : this.book.progress.spineIndex;
      await this.loadScrollChapter(idx);
    } else if (wasScroll) {
      await this.exitScrollMode();
    }
  }

  private async exitScrollMode(): Promise<void> {
    if (this.book === null) {
      return;
    }
    try {
      if (this.book.sourceType === BookSourceType.ONLINE) {
        if (this.scrollChapter !== this.currentChapterIndex) {
          await this.jumpOnlineChapter(this.scrollChapter);
          return;
        }
        await this.controller.startPlay(0, '');
      } else {
        await this.controller.startPlay(this.scrollChapter, '');
        this.book.progress.spineIndex = this.scrollChapter;
        this.book.progress.domPos = '';
        this.book.progress.updatedAt = Date.now();
        await BookStore.saveBook(this.book);
      }
    } catch (err) {
      hilog.warn(0x0000, TAG, 'exit scroll mode failed');
    }
  }

  private async loadScrollChapter(index: number): Promise<void> {
    if (this.book === null) {
      return;
    }
    const total: number = this.scrollChapterCount();
    if (total <= 0) {
      this.scrollText = '';
      this.scrollParas = [];
      this.scrollParaSegs = [];
      this.scrollTitle = '';
      this.scrollLoading = false;
      return;
    }
    const target: number = Math.max(0, Math.min(total - 1, index));
    this.scrollChapter = target;
    this.scrollLoading = true;
    let text: string = '';
    let title: string = '';
    try {
      if (this.book.sourceType === BookSourceType.ONLINE) {
        const chapter: ChapterItem | undefined = this.book.chapters[target];
        title = chapter ? chapter.title : `第 ${target + 1} 章`;
        let cached: string = await BookStore.readChapterCache(this.book.id, target);
        if (cached.trim().length === 0) {
          await this.prepareOnlineChapter(this.book, target);
          cached = await BookStore.readChapterCache(this.book.id, target);
        }
        text = cached;
      } else if (this.parser !== null) {
        const raw: string = await this.parser.getSpineItemContent(target);
        text = raw ?? '';
        if (text.indexOf('<') >= 0 && text.indexOf('>') > 0) {
          text = LegadoDom.stripTags(text);
        }
        const spine: bookParser.SpineItem | undefined = this.spineList[target];
        if (spine !== undefined) {
          const matched: bookParser.CatalogItem | undefined = this.catalog.find(
            (c: bookParser.CatalogItem) => (c.resourceFile || '') === (spine.href || '')
          );
          if (matched !== undefined && matched.catalogName.length > 0) {
            title = matched.catalogName;
          }
        }
      }
    } catch (err) {
      hilog.warn(0x0000, TAG, 'load scroll chapter failed');
    }
    text = text.replace(/\r/g, '').replace(/[ \t]+$/gm, '');
    if (title.length === 0 && text.length > 0) {
      const lineEnd: number = text.indexOf('\n');
      const firstLine: string = lineEnd > 0 ? text.substring(0, lineEnd).trim() : '';
      if (firstLine.length > 0 && firstLine.length <= 30) {
        title = firstLine;
      }
    }
    this.scrollTitle = title;
    this.scrollText = text;
    this.scrollParas = this.buildScrollParas(text, title);
    this.scrollParaSegs = this.scrollParas.map((para: string) => this.splitScrollSegs(para));
    this.scrollLoading = false;
    if (this.book.sourceType === BookSourceType.ONLINE) {
      this.currentChapterIndex = target;
      this.book.progress.chapterIndex = target;
      this.book.progress.spineIndex = 0;
    } else {
      this.book.progress.spineIndex = target;
      this.book.progress.domPos = '';
    }
    this.book.progress.updatedAt = Date.now();
    BookStore.saveBook(this.book).catch(() => {
      hilog.warn(0x0000, TAG, 'save scroll progress failed');
    });
    setTimeout(() => {
      try {
        this.scrollScroller.scrollEdge(Edge.Top);
      } catch (err) {
        hilog.warn(0x0000, TAG, 'scroll to top failed');
      }
    }, 0);
  }

  /**
   * 按 ReaderKit 分页排版对齐滚动模式的段落：
   * 1. 原文每一行（非空）是一个段落；段首统一补两个全角字符缩进（原文自带缩进先剥掉再加，不叠加）
   * 2. 段与段之间的额外间距由 scrollReader 里统一给（分页模式下实测约为半行行距）
   * 3. 原文中的空行保留为空段，按一整行高度占位
   * 4. 正文首行与章节标题相同时去掉该行，避免标题出现两次
   */
  private buildScrollParas(text: string, title: string): string[] {
    const rawLines: string[] = text.split('\n');
    const lines: string[] = [];
    for (let i: number = 0; i < rawLines.length; i++) {
      lines.push(rawLines[i].replace(/\r/g, '').replace(/[ \t]+$/g, ''));
    }
    while (lines.length > 0 && lines[0].trim().length === 0) {
      lines.shift();
    }
    while (lines.length > 0 && lines[lines.length - 1].trim().length === 0) {
      lines.pop();
    }
    if (lines.length > 0 && title.length > 0) {
      const normTitle: string = title.replace(/[\s\u3000]/g, '');
      const normFirst: string = lines[0].replace(/[\s\u3000]/g, '');
      if (normTitle.length > 0 && normFirst === normTitle) {
        lines.shift();
        while (lines.length > 0 && lines[0].trim().length === 0) {
          lines.shift();
        }
      }
    }
    const paras: string[] = [];
    for (let i: number = 0; i < lines.length; i++) {
      const line: string = lines[i];
      if (line.trim().length === 0) {
        paras.push('');
      } else {
        paras.push('\u3000\u3000' + line.replace(/^[\s\u3000]+/, ''));
      }
    }
    return paras;
  }

  /**
   * 拆分段落为若干文本段，把连续的省略号（…）单独成段：
   * 系统默认字体里 U+2026 的六个点是贴基线（贴底）的，分页引擎的省略号在行中线，
   * 渲染时给省略号段加 baselineOffset 上抬约 0.32 个字高，让它回到行中。
   */
  private splitScrollSegs(para: string): ScrollSeg[] {
    const segs: ScrollSeg[] = [];
    if (para.length === 0) {
      segs.push(new ScrollSeg(' ', false));
      return segs;
    }
    let buf: string = '';
    let i: number = 0;
    while (i < para.length) {
      const ch: string = para.charAt(i);
      if (ch === '\u2026') {
        if (buf.length > 0) {
          segs.push(new ScrollSeg(buf, false));
          buf = '';
        }
        let dots: string = '';
        while (i < para.length && para.charAt(i) === '\u2026') {
          dots += '\u2026';
          i++;
        }
        segs.push(new ScrollSeg(dots, true));
      } else {
        buf += ch;
        i++;
      }
    }
    if (buf.length > 0) {
      segs.push(new ScrollSeg(buf, false));
    }
    return segs;
  }

  private async stepScrollChapter(delta: number): Promise<void> {
    if (this.book === null) {
      return;
    }
    const target: number = this.scrollChapter + delta;
    if (target < 0 || target >= this.scrollChapterCount()) {
      return;
    }
    if (this.book.sourceType === BookSourceType.ONLINE) {
      await this.jumpOnlineChapter(target);
      return;
    }
    await this.loadScrollChapter(target);
  }

  private async applySetting(withTheme: boolean = false): Promise<void> {
    this.syncReaderSetting(withTheme);
    try {
      this.controller.setPageConfig(this.readerSetting);
    } catch (err) {
      hilog.error(0x0000, TAG, 'setPageConfig failed');
      this.safeToast('应用阅读设置失败');
    }
    this.settings.fontSize = this.fontSize;
    this.settings.lineHeight = this.lineHeight;
    this.settings.nightMode = this.nightMode;
    this.settings.themeMode = this.themeMode;
    this.settings.flipMode = this.flipMode;
    this.settings.themeColor = this.readerSetting.themeColor;
    this.settings.fontColor = this.readerSetting.fontColor;
    await BookStore.saveSettings(this.settings);
  }

  private stripForSearch(raw: string): string {
    let text: string = raw ?? '';
    if (text.indexOf('<') >= 0 && text.indexOf('>') > 0) {
      text = LegadoDom.stripTags(text);
    }
    return text.replace(/\r/g, '');
  }

  private makeSnippet(text: string, idx: number, kwLen: number): string {
    const from: number = Math.max(0, idx - 16);
    const to: number = Math.min(text.length, idx + kwLen + 32);
    const body: string = text.substring(from, to).replace(/\s+/g, ' ').trim();
    return `${from > 0 ? '…' : ''}${body}${to < text.length ? '…' : ''}`;
  }

  /** 在章节正文里按顺序记录每个目录标题首次出现的位置，用于把命中位置归属到章节 */
  private buildCatalogMarks(text: string): CatalogMark[] {
    const marks: CatalogMark[] = [];
    let cursor: number = 0;
    for (let i: number = 0; i < this.catalog.length; i++) {
      const title: string = (this.catalog[i].catalogName ?? '').trim();
      if (title.length === 0) {
        continue;
      }
      const pos: number = text.indexOf(title, cursor);
      if (pos < 0) {
        continue;
      }
      const mark: CatalogMark = { pos: pos, title: title, href: this.catalog[i].href ?? '' };
      marks.push(mark);
      cursor = pos + title.length;
    }
    return marks;
  }

  private findMark(marks: CatalogMark[], idx: number): CatalogMark | null {
    let found: CatalogMark | null = null;
    for (let i: number = 0; i < marks.length; i++) {
      if (marks[i].pos > idx) {
        break;
      }
      found = marks[i];
    }
    return found;
  }

  private async collectLocalHits(keyword: string, hits: SearchHit[]): Promise<void> {
    if (this.parser === null) {
      return;
    }
    const needle: string = keyword.toLowerCase();
    for (let s: number = 0; s < this.spineList.length && hits.length < 200; s++) {
      const text: string = this.stripForSearch(await this.chapterSpeechText(s));
      if (text.length === 0) {
        continue;
      }
      const marks: CatalogMark[] = this.buildCatalogMarks(text);
      const lower: string = text.toLowerCase();
      let from: number = 0;
      let perSpine: number = 0;
      let lastIdx: number = -1000;
      while (hits.length < 200 && perSpine < 30) {
        const idx: number = lower.indexOf(needle, from);
        if (idx < 0) {
          break;
        }
        from = idx + Math.max(1, needle.length);
        if (idx - lastIdx < 40) {
          continue;
        }
        lastIdx = idx;
        perSpine++;
        const mark: CatalogMark | null = this.findMark(marks, idx);
        let domPos: string = '';
        if (mark !== null && this.parser !== null) {
          try {
            domPos = this.parser.getDomPosByCatalogHref(mark.href) ?? '';
          } catch (err) {
            domPos = '';
          }
        }
        const hit: SearchHit = {
          id: `l_${s}_${idx}`,
          online: false,
          chapterIndex: -1,
          spineIndex: s,
          title: mark !== null ? mark.title : `第 ${s + 1} 部分`,
          snippet: this.makeSnippet(text, idx, keyword.length),
          domPos: domPos
        };
        hits.push(hit);
      }
    }
  }

  private async collectOnlineHits(keyword: string, hits: SearchHit[]): Promise<number> {
    if (this.book === null) {
      return 0;
    }
    const book: BookItem = this.book;
    const needle: string = keyword.toLowerCase();
    const total: number = this.onlineChapters.length;
    const start: number = Math.max(0, Math.min(this.currentChapterIndex, total - 1));
    const deadline: number = Date.now() + 15000;
    let source: BookSource | null = null;
    this.searchTimedOut = false;
    let scanned: number = 0;
    for (let offset: number = 0; offset < total && hits.length < 100; offset++) {
      if (Date.now() > deadline) {
        this.searchTimedOut = true;
        break;
      }
      const order: number[] = offset === 0 ? [start] : [start + offset, start - offset];
      for (let k: number = 0; k < order.length; k++) {
        const ci: number = order[k];
        if (ci < 0 || ci >= total) {
          continue;
        }
        if (Date.now() > deadline) {
          this.searchTimedOut = true;
          break;
        }
        const chapter: ChapterItem = this.onlineChapters[ci];
        let text: string = await BookStore.readChapterCache(book.id, ci);
        if (text.trim().length === 0) {
          if (source === null) {
            const sources: BookSource[] = await BookStore.getSources();
            const found: BookSource | undefined = sources.find((s: BookSource) => s.id === book.sourceId);
            source = found ? found : null;
          }
          if (source === null) {
            break;
          }
          try {
            const content: string = await SourceEngine.fetchContent(source, chapter.url);
            await BookStore.writeChapterCache(book.id, ci, chapter.title, content);
            text = `${chapter.title}\n\n${content}`;
          } catch (err) {
            hilog.warn(0x0000, TAG, 'search fetch chapter failed: %{public}s', `${ci}`);
            continue;
          }
        }
        scanned++;
        const clean: string = this.stripForSearch(text);
        const lower: string = clean.toLowerCase();
        let from: number = 0;
        let perChapter: number = 0;
        let lastIdx: number = -1000;
        while (hits.length < 100 && perChapter < 20) {
          const idx: number = lower.indexOf(needle, from);
          if (idx < 0) {
            break;
          }
          from = idx + Math.max(1, needle.length);
          if (idx - lastIdx < 40) {
            continue;
          }
          lastIdx = idx;
          perChapter++;
          const hit: SearchHit = {
            id: `o_${ci}_${idx}`,
            online: true,
            chapterIndex: ci,
            spineIndex: 0,
            title: chapter.title,
            snippet: this.makeSnippet(clean, idx, keyword.length),
            domPos: ''
          };
          hits.push(hit);
        }
      }
    }
    return scanned;
  }

  private async runSearch(): Promise<void> {
    const keyword: string = this.searchKeyword.trim();
    if (keyword.length === 0) {
      this.safeToast('请输入搜索关键词');
      return;
    }
    if (this.searching || this.book === null) {
      return;
    }
    this.searching = true;
    this.searchDone = false;
    this.searchResults = [];
    this.searchStatus = this.book.sourceType === BookSourceType.ONLINE
      ? `正在搜索「${keyword}」：已缓存章节直接查，未缓存的按需抓取，最多搜 15 秒…`
      : `正在搜索「${keyword}」…`;
    try {
      const hits: SearchHit[] = [];
      if (this.book.sourceType === BookSourceType.ONLINE) {
        const scanned: number = await this.collectOnlineHits(keyword, hits);
        const scope: string = `已搜 ${scanned} 章${this.searchTimedOut ? '（达到时间上限，未搜完）' : ''}`;
        this.searchStatus = hits.length > 0 ? `${scope}，找到 ${hits.length} 处` : `${scope}，没有找到「${keyword}」`;
      } else {
        await this.collectLocalHits(keyword, hits);
        this.searchStatus = hits.length > 0 ? `全书找到 ${hits.length} 处` : `没有找到「${keyword}」`;
      }
      this.searchResults = hits;
      this.searchDone = true;
    } catch (err) {
      const msg: string = err instanceof Error ? err.message : '搜索失败';
      this.searchStatus = `搜索失败：${msg}`;
      hilog.error(0x0000, TAG, 'runSearch failed: %{public}s', msg);
    } finally {
      this.searching = false;
    }
  }

  private jumpToHit(hit: SearchHit): void {
    if (hit.online) {
      this.jumpOnlineChapter(hit.chapterIndex);
      return;
    }
    this.jumpLocalHit(hit);
  }

  private async jumpLocalHit(hit: SearchHit): Promise<void> {
    if (this.ttsActive) {
      this.stopTts();
    }
    try {
      await this.controller.startPlay(hit.spineIndex, hit.domPos);
      this.closeMenu();
    } catch (err) {
      hilog.error(0x0000, TAG, 'jump search hit failed');
      this.safeToast('跳转失败');
    }
  }

  private toolIcon(key: string, active: boolean): Resource {
    if (key === 'catalog') {
      return active ? $r('app.media.ic_reader_catalog_on')
        : (this.nightMode ? $r('app.media.ic_reader_catalog_dark') : $r('app.media.ic_reader_catalog'));
    }
    if (key === 'search') {
      return active ? $r('app.media.ic_reader_search_on')
        : (this.nightMode ? $r('app.media.ic_reader_search_dark') : $r('app.media.ic_reader_search'));
    }
    if (key === 'tts' || key === 'voice') {
      return active ? $r('app.media.ic_reader_tts_on')
        : (this.nightMode ? $r('app.media.ic_reader_tts_dark') : $r('app.media.ic_reader_tts'));
    }
    return active ? $r('app.media.ic_reader_settings_on')
      : (this.nightMode ? $r('app.media.ic_reader_settings_dark') : $r('app.media.ic_reader_settings'));
  }

  private toolColor(active: boolean): string {
    return active ? '#B86B4B' : this.textColor();
  }

  private toggleToolPanel(key: string): void {
    // 再次点同一个工具就收起面板；panelMode 留到弹窗真正消失再清，关闭动画期间内容不会先消失
    if (this.panelActive(key)) {
      this.panelOpen = false;
      this.closePanelDialog();
      return;
    }
    this.panelMode = key;
    this.panelOpen = true;
    this.openPanelDialog();
  }

  private panelActive(key: string): boolean {
    return this.panelOpen && this.panelMode === key;
  }

  /** 顶栏 / 底栏显隐：透明度渐隐配合位移，展开稍慢、收起稍快 */
  private setMenuVisible(visible: boolean): void {
    if (this.showMenu === visible) {
      return;
    }
    this.getUIContext().animateTo({ duration: visible ? 260 : 200, curve: Curve.FastOutSlowIn }, () => {
      this.showMenu = visible;
    });
  }

  private closeMenu(): void {
    this.panelOpen = false;
    this.closePanelDialog();
    this.setMenuVisible(false);
  }

  private stepLineHeight(delta: number): void {
    const next: number = Math.min(2.6, Math.max(1.2, Math.round((this.lineHeight + delta) * 100) / 100));
    if (next === this.lineHeight) {
      return;
    }
    this.lineHeight = next;
    this.applySetting();
  }

  /** 弹窗内容可滚动区域的上限（约屏幕高度的 56%，vp） */
  private panelMaxHeightVp(): number {
    try {
      const density: number = display.getDefaultDisplaySync().densityPixels;
      const heightPx: number = display.getDefaultDisplaySync().height;
      return density > 0 ? Math.round(heightPx / density * 0.56) : 400;
    } catch (err) {
      return 400;
    }
  }

  /** API 26 沉浸光感仅对系统组件生效：Dialog 默认启用 ImmersiveMaterial，普通 Column 挂 systemMaterial 会 out of scope；不设 height 时弹窗随内容自适应 */
  private openPanelDialog(): void {
    if (this.panelDialogId >= 0) {
      return;
    }
    const gen: number = ++this.panelGen;
    const dialogOffset: Offset = { dx: 0, dy: -(64 + this.navIndicatorVp + 4) };
    const dialogRadius: BorderRadiuses = { topLeft: 24, topRight: 24, bottomLeft: 24, bottomRight: 24 };
    const options: promptAction.CustomDialogOptions = {
      builder: () => { this.panelDialogContent(); },
      alignment: DialogAlignment.Bottom,
      offset: dialogOffset,
      width: '88%',
      cornerRadius: dialogRadius,
      maskColor: Color.Transparent,
      isModal: false,
      autoCancel: true,
      onWillDismiss: (action: DismissDialogAction) => {
        if (gen !== this.panelGen) {
          return;
        }
        // 点击空白 / 返回键关闭：不主动 dismiss、不清 panelMode，让弹窗带着当前内容完整播完退出动画
        this.panelDialogId = -1;
        this.panelOpen = false;
        this.setMenuVisible(false);
      },
      onDidDisappear: () => {
        // 旧弹窗的消失回调不能动新弹窗的状态
        if (gen !== this.panelGen) {
          return;
        }
        // 弹窗彻底消失后再清空内容，避免关闭过程中闪出白色空底
        this.panelDialogId = -1;
        this.panelOpen = false;
        this.panelMode = 'none';
      }
    };
    this.getUIContext().getPromptAction().openCustomDialog(options).then((id: number) => {
      this.panelDialogId = id;
      if (gen !== this.panelGen || !this.panelOpen) {
        // 打开回调返回前用户已经关闭，补一次关闭
        try {
          this.getUIContext().getPromptAction().closeCustomDialog(id);
        } catch (err) {
          hilog.warn(0x0000, TAG, 'close pending dialog failed');
        }
      }
    }).catch((err: Error) => {
      hilog.warn(0x0000, TAG, 'open panel dialog failed');
    });
  }

  private closePanelDialog(): void {
    const id: number = this.panelDialogId;
    if (id >= 0) {
      this.panelDialogId = -1;
      try {
        this.getUIContext().getPromptAction().closeCustomDialog(id);
      } catch (err) {
        hilog.warn(0x0000, TAG, 'close panel dialog failed');
      }
    }
  }

  private panelBg(): string {
    return this.nightMode ? '#1C1C1E' : '#FFFFFF';
  }

  private textColor(): string {
    return this.nightMode ? THEME_TEXT_NIGHT : THEME_TEXT_DAY;
  }

  @Builder
  panelDialogContent(): void {
    // 系统弹窗的沉浸材质固定偏亮，不随应用夜间模式变化；夜间在此叠深色底，四个面板一起生效
    Column() {
      if (this.panelMode === 'catalog') {
        this.catalogDialogContent();
      } else if (this.panelMode === 'search') {
        this.searchPanel();
      } else if (this.panelMode === 'voice') {
        this.voicePanel();
      } else if (this.panelMode === 'settings') {
        this.settingPanel();
      }
    }
    .width('100%')
    // 夜间应用切到深色色彩模式后，系统毛玻璃本身就是深色；这里只叠一层半透明深色压住亮度，保留通透感
    .backgroundColor(this.nightMode ? '#991C1C1E' : '#00000000')
    .borderRadius(24)
  }

  @Builder
  catalogDialogContent(): void {
    Column() {
      Text('目录')
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.textColor())
        .alignSelf(ItemAlign.Start)
        .padding({ left: 20, top: 14, bottom: 10 })

      Scroll() {
        Column({ space: 2 }) {
          if (this.book && this.book.sourceType === BookSourceType.ONLINE) {
            ForEach(this.onlineChapters, (item: ChapterItem) => {
              Text(item.title)
                .fontSize(14)
                .fontColor(item.index === this.currentChapterIndex ? '#B86B4B' : this.textColor())
                .width('100%')
                .padding({ left: 20, right: 20, top: 10, bottom: 10 })
                .onClick(() => {
                  this.jumpOnlineChapter(item.index);
                })
            }, (item: ChapterItem) => `${item.index}`)
          } else {
            ForEach(this.catalog, (item: bookParser.CatalogItem) => {
              Text(item.catalogName)
                .fontSize(14)
                .fontColor(this.textColor())
                .width('100%')
                .padding({ left: 20, right: 20, top: 10, bottom: 10 })
                .onClick(() => {
                  this.jumpLocalCatalog(item);
                })
            }, (item: bookParser.CatalogItem) => `${item.catalogId}`)
          }
        }
        .width('100%')
      }
      .constraintSize({ maxHeight: this.panelMaxHeightVp() })
      .width('100%')
    }
    .width('100%')
  }

  /** 全局外观切换（跟随系统 / 浅色 / 深色）：整个应用一起变，系统色彩模式、窗口底色同步更新 */
  private setAppearance(mode: string): void {
    if (mode === this.themeMode) {
      return;
    }
    ImmersiveWindow.applyAppearance(mode);
    this.settings.themeMode = mode;
    this.applySetting(true);
  }

  @Builder
  appearanceBtn(label: string, mode: string): void {
    Button(label)
      .fontSize(12)
      .height(32)
      .padding({ left: 10, right: 10 })
      .fontColor(this.themeMode === mode ? '#FFFFFF' : this.textColor())
      .backgroundColor(this.themeMode === mode ? '#3D5A4C' : (this.nightMode ? '#2C2C2E' : '#E5DFD4'))
      .onClick(() => {
        this.setAppearance(mode);
      })
  }

  @Builder
  settingPanel(): void {
    Column({ space: 16 }) {
      Row() {
        Text('字号')
          .fontSize(14)
          .fontColor(this.textColor())
        Button('-')
          .width(36)
          .height(32)
          .onClick(() => {
            this.fontSize = Math.max(12, this.fontSize - 1);
            this.applySetting();
          })
        Text(`${this.fontSize}`)
          .fontSize(14)
          .fontColor(this.textColor())
          .width(36)
          .textAlign(TextAlign.Center)
        Button('+')
          .width(36)
          .height(32)
          .onClick(() => {
            this.fontSize = Math.min(30, this.fontSize + 1);
            this.applySetting();
          })
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceBetween)

      Row() {
        Text('行距')
          .fontSize(14)
          .fontColor(this.textColor())
        Button('-')
          .width(36)
          .height(32)
          .onClick(() => {
            this.stepLineHeight(-0.05);
          })
        Text(this.lineHeight.toFixed(2))
          .fontSize(14)
          .fontColor(this.textColor())
          .width(40)
          .textAlign(TextAlign.Center)
        Button('+')
          .width(36)
          .height(32)
          .onClick(() => {
            this.stepLineHeight(0.05);
          })
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceBetween)

      Row() {
        Text('翻页方式')
          .fontSize(14)
          .fontColor(this.textColor())
        Row({ space: 8 }) {
          Button('仿真')
            .fontSize(12)
            .height(32)
            .fontColor(this.flipMode === '0' ? '#FFFFFF' : this.textColor())
            .backgroundColor(this.flipMode === '0' ? '#3D5A4C' : (this.nightMode ? '#2C2C2E' : '#E5DFD4'))
            .onClick(() => {
              this.setFlipMode('0');
            })
          Button('横滑')
            .fontSize(12)
            .height(32)
            .fontColor(this.flipMode === '1' ? '#FFFFFF' : this.textColor())
            .backgroundColor(this.flipMode === '1' ? '#3D5A4C' : (this.nightMode ? '#2C2C2E' : '#E5DFD4'))
            .onClick(() => {
              this.setFlipMode('1');
            })
          Button('滚动')
            .fontSize(12)
            .height(32)
            .fontColor(this.flipMode === '2' ? '#FFFFFF' : this.textColor())
            .backgroundColor(this.flipMode === '2' ? '#3D5A4C' : (this.nightMode ? '#2C2C2E' : '#E5DFD4'))
            .onClick(() => {
              this.setFlipMode('2');
            })
        }
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceBetween)

      Row() {
        Text('外观')
          .fontSize(14)
          .fontColor(this.textColor())
        Row({ space: 6 }) {
          this.appearanceBtn('跟随系统', 'system')
          this.appearanceBtn('浅色', 'light')
          this.appearanceBtn('深色', 'dark')
        }
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceBetween)
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 18, bottom: 20 })
  }

  @Builder
  voicePanel(): void {
    Column({ space: 14 }) {
      Row() {
        Text('听书')
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.textColor())
          .layoutWeight(1)
        Text(this.ttsLoading ? '准备中' : (this.ttsActive ? (this.ttsPlaying ? '朗读中' : '已暂停') : '未开始'))
          .fontSize(12)
          .fontColor(this.ttsPlaying ? '#3D5A4C' : '#7A746B')
      }
      .width('100%')

      Row() {
        Text('音色')
          .fontSize(14)
          .fontColor(this.textColor())
        Row({ space: 8 }) {
          Button('女声·晓珊')
            .fontSize(12)
            .height(32)
            .backgroundColor(this.ttsPerson === 13 ? '#3D5A4C' : '#E5DFD4')
            .fontColor(this.ttsPerson === 13 ? '#FFFFFF' : '#24221F')
            .onClick(() => {
              this.changePerson(13);
            })
          Button('男声·飞哲')
            .fontSize(12)
            .height(32)
            .backgroundColor(this.ttsPerson === 21 ? '#3D5A4C' : '#E5DFD4')
            .fontColor(this.ttsPerson === 21 ? '#FFFFFF' : '#24221F')
            .onClick(() => {
              this.changePerson(21);
            })
        }
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceBetween)

      Row() {
        Text('语速')
          .fontSize(14)
          .fontColor(this.textColor())
        Row({ space: 8 }) {
          Button('-')
            .width(36)
            .height(32)
            .onClick(() => {
              this.changeSpeed(-0.1);
            })
          Text(`${this.ttsSpeed.toFixed(1)}x`)
            .fontSize(14)
            .fontColor(this.textColor())
            .width(48)
            .textAlign(TextAlign.Center)
          Button('+')
            .width(36)
            .height(32)
            .onClick(() => {
              this.changeSpeed(0.1);
            })
        }
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceBetween)

      if (this.ttsActive || this.ttsLoading) {
        Text(this.ttsLoading
          ? '正在加载章节…'
          : `第 ${this.ttsProgress}/${this.ttsTotal} 段${this.ttsPreview.length > 0 ? '：' + this.ttsPreview : ''}`)
          .fontSize(11)
          .fontColor('#7A746B')
          .width('100%')
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      if (this.ttsHint.length > 0) {
        Text(this.ttsHint)
          .fontSize(11)
          .fontColor('#B86B4B')
          .width('100%')
      }

      Row({ space: 10 }) {
        Button(this.ttsLoading ? '准备中...' : (this.ttsActive ? (this.ttsPlaying ? '暂停朗读' : '继续朗读') : '开始朗读'))
          .layoutWeight(1)
          .height(38)
          .fontSize(13)
          .backgroundColor('#3D5A4C')
          .fontColor('#FFFFFF')
          .enabled(!this.ttsLoading && !this.ttsStarting)
          .onClick(() => {
            this.toggleTts();
          })
        if (this.ttsActive) {
          Button('停止')
            .layoutWeight(1)
            .height(38)
            .fontSize(13)
            .backgroundColor('#E5DFD4')
            .fontColor('#24221F')
            .onClick(() => {
              this.stopTts();
            })
        }
      }
      .width('100%')

      Text('使用系统离线语音，从本章开头读起，读完自动进入下一章；屏幕会跟随朗读进度翻页。')
        .fontSize(10)
        .fontColor('#9A948A')
        .width('100%')
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 18, bottom: 20 })
  }

  @Builder
  searchPanel(): void {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        TextInput({ text: this.searchKeyword, placeholder: '搜索本书内容' })
          .layoutWeight(1)
          .height(40)
          .fontSize(14)
          .placeholderColor('#9A948A')
          .backgroundColor(this.nightMode ? '#2C2C2E' : '#14000000')
          .fontColor(this.textColor())
          .onChange((value: string) => {
            this.searchKeyword = value;
          })
          .onSubmit(() => {
            this.runSearch();
          })
        Button(this.searching ? '搜索中' : '搜索')
          .height(40)
          .fontSize(13)
          .backgroundColor('#3D5A4C')
          .fontColor('#FFFFFF')
          .enabled(!this.searching)
          .onClick(() => {
            this.runSearch();
          })
      }
      .width('100%')
      .padding({ left: 20, right: 20 })

      if (this.searchStatus.length > 0) {
        Text(this.searchStatus)
          .fontSize(11)
          .fontColor('#7A746B')
          .width('100%')
          .padding({ left: 20, right: 20 })
      }

      Scroll() {
        Column({ space: 2 }) {
          ForEach(this.searchResults, (hit: SearchHit) => {
            Column({ space: 3 }) {
              Text(hit.title)
                .fontSize(13)
                .fontColor('#B86B4B')
                .width('100%')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(hit.snippet)
                .fontSize(12)
                .fontColor(this.textColor())
                .width('100%')
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
            .padding({ left: 20, right: 20, top: 9, bottom: 9 })
            .onClick(() => {
              this.jumpToHit(hit);
            })
          }, (hit: SearchHit) => hit.id)
        }
        .width('100%')
      }
      .constraintSize({ maxHeight: this.panelMaxHeightVp() })
      .width('100%')
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
    }
    .width('100%')
    .padding({ top: 14 })
  }

  /** 按各图标 PNG 的图形占比微调内边距，保持 22vp 占位与文字对齐的同时统一视觉大小 */
  private toolIconPadding(key: string): Padding {
    if (key === 'settings') {
      return { left: 2, right: 2, top: 2, bottom: 2 };
    }
    if (key === 'catalog') {
      return { left: 1, right: 1, top: 1, bottom: 1 };
    }
    return { left: 0, right: 0, top: 0, bottom: 0 };
  }

  @Builder
  toolItem(key: string, label: string): void {
    Column({ space: 3 }) {
      Image(this.toolIcon(key, this.panelActive(key)))
        .width(22)
        .height(22)
        .padding(this.toolIconPadding(key))
        .objectFit(ImageFit.Contain)
      Text(label)
        .fontSize(11)
        .fontColor(this.toolColor(this.panelActive(key)))
    }
    .width('100%')
    .height(64)
    .justifyContent(FlexAlign.Center)
    .onClick(() => {
      this.toggleToolPanel(key);
    })
  }

  /** 沉浸光感只在 Navigation 标题栏 / 横向 Tabs 底部 TabBar 等系统范围内生效 */
  private glassMaterial(): uiMaterial.ImmersiveMaterial {
    const options: uiMaterial.ImmersiveOptions = {
      style: uiMaterial.ImmersiveStyle.THIN,
      colorInvert: true,
      interactive: true,
      lightEffect: {}
    };
    // 系统材质默认是浅色玻璃，夜间首帧/重建时会先白一下；指定深色着色让材质从第一帧就是深色
    if (this.nightMode) {
      options.materialColor = '#661C1C1E';
    }
    return new uiMaterial.ImmersiveMaterial(options);
  }

  /** 顶栏置于 Navigation 标题栏内，沉浸光感才会生效；外层占住状态栏高度但透明，玻璃只包按钮条，不把状态栏裹进去 */
  @Builder
  readerTopBar(): void {
    Row() {
      Stack({ alignContent: Alignment.Start }) {
        // 书名在整条中轴居中，左右留出返回键的宽度，书名过长时省略而不压到按键
        Text(this.bookTitle)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.textColor())
          .width('100%')
          .padding({ left: 56, right: 56 })
          .textAlign(TextAlign.Center)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Button() {
          SymbolGlyph($r('sys.symbol.chevron_left'))
            .fontSize(20)
            .fontColor([this.textColor()])
        }
        .width(40)
        .height(40)
        .padding(0)
        .type(ButtonType.Circle)
        .backgroundColor(Color.Transparent)
        .onClick(() => {
          this.getUIContext().getRouter().back();
        })
      }
      .width('100%')
      .height(48)
      .padding({ left: 6, right: 6 })
      .borderRadius(24)
      .backgroundColor(Color.Transparent)
      .systemMaterial(this.glassMaterial())
    }
    .width('100%')
    .height(48 + this.statusBarVp)
    .padding({ top: this.statusBarVp })
    .opacity(this.showMenu ? 1 : 0)
    .translate({ y: this.showMenu ? 0 : -28 })
    // None 只关自身、子节点仍会拦点击；用 BLOCK_DESCENDANTS 让整棵隐藏子树都不参与触摸测试
    .hitTestBehavior(this.showMenu ? HitTestMode.Default : HitTestMode.BLOCK_DESCENDANTS)
    .onClick(() => {
      this.closeMenu();
    })
  }

  /** 底栏置于横向 Tabs(BarPosition.End) 的悬浮 TabBar 内，沉浸光感才会生效 */
  @Builder
  readerBar(): void {
    Tabs({ barPosition: BarPosition.End }) {
      TabContent() {
        Column() {
        }
        .width('100%')
        .height('100%')
      }
      .tabBar(this.toolItem('catalog', '目录'))

      TabContent() {
        Column() {
        }
        .width('100%')
        .height('100%')
      }
      .tabBar(this.toolItem('search', '搜索'))

      TabContent() {
        Column() {
        }
        .width('100%')
        .height('100%')
      }
      .tabBar(this.toolItem('voice', '听书'))

      TabContent() {
        Column() {
        }
        .width('100%')
        .height('100%')
      }
      .tabBar(this.toolItem('settings', '设置'))
    }
    .width('100%')
    .height(96)
    .backgroundColor(Color.Transparent)
    .barHeight(64)
    .barOverlap(true)
    .barBackgroundColor(Color.Transparent)
    .scrollable(false)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
    .barFloatingStyle({
      adaptToHandedness: false,
      barBottomMargin: this.navIndicatorVp,
      maskHeight: 0,
      systemMaterial: this.glassMaterial()
    })
  }

  /** 滚动模式：用纵向 Scroll 承载章节正文，替代 ReaderKit 的分页翻面 */
  @Builder
  scrollReader(): void {
    Column() {
      Scroll(this.scrollScroller) {
        Column({ space: 0 }) {
          if (this.scrollTitle.length > 0) {
            // 与分页引擎一致：标题左对齐、加粗、约为正文 1.33 倍字号，下方留出约 1.2 倍标题字号的间距
            Text(this.scrollTitle)
              .fontSize(Math.round(this.fontSize * 1.33))
              .fontWeight(FontWeight.Bold)
              .fontColor(this.nightMode ? THEME_TEXT_NIGHT : THEME_TEXT_DAY)
              .width('100%')
              .textAlign(TextAlign.Start)
              .margin({ top: 0, bottom: Math.round(this.fontSize * 1.33) * 1.2 })
          }
          if (this.scrollLoading) {
            Text('正在加载本章内容…')
              .fontSize(14)
              .fontColor(this.nightMode ? '#9A948A' : '#7A746B')
          } else if (this.scrollParas.length > 0) {
            // 逐段渲染：字号、行距、缩进与分页模式保持一致，切换翻页方式不改变正文排版
            ForEach(this.scrollParas, (para: string, index: number) => {
              // 段间额外间距按分页实测约为半个行高；首段、空行后、空行本身不加
              Text() {
                ForEach(this.scrollParaSegs[index] ?? [], (seg: ScrollSeg) => {
                  Span(seg.text)
                    .baselineOffset(seg.raised ? LengthMetrics.vp(this.fontSize * 0.32) : LengthMetrics.vp(0))
                }, (seg: ScrollSeg, segIndex: number) => `${segIndex}-${seg.text.length}-${seg.raised ? 1 : 0}`)
              }
              .fontSize(this.fontSize)
              .lineHeight(this.fontSize * this.lineHeight)
              .fontColor(this.nightMode ? THEME_TEXT_NIGHT : THEME_TEXT_DAY)
              .width('100%')
              .margin({
                top: (para.length > 0 && index > 0 && this.scrollParas[index - 1].length > 0)
                  ? this.fontSize * this.lineHeight * 0.5 : 0
              })
            }, (para: string, index: number) => `${index}-${para.length}-${para}`)
          } else {
            Text('本章暂无内容')
              .fontSize(this.fontSize)
              .lineHeight(this.fontSize * this.lineHeight)
              .fontColor(this.nightMode ? THEME_TEXT_NIGHT : THEME_TEXT_DAY)
              .width('100%')
          }
          Row({ space: 12 }) {
            Button('上一章')
              .fontSize(13)
              .height(36)
              .layoutWeight(1)
              .backgroundColor(this.nightMode ? '#2C2C2E' : '#EDEDED')
              .fontColor(this.nightMode ? THEME_TEXT_NIGHT : THEME_TEXT_DAY)
              .enabled(!this.scrollLoading && this.scrollChapter > 0)
              .onClick(() => {
                this.stepScrollChapter(-1);
              })
            Button('下一章')
              .fontSize(13)
              .height(36)
              .layoutWeight(1)
              .backgroundColor(this.nightMode ? '#2C2C2E' : '#EDEDED')
              .fontColor(this.nightMode ? THEME_TEXT_NIGHT : THEME_TEXT_DAY)
              .enabled(!this.scrollLoading && this.scrollChapter < this.scrollChapterCount() - 1)
              .onClick(() => {
                this.stepScrollChapter(1);
              })
          }
          .width('100%')
          .margin({ top: 24, bottom: 20 })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding({
          left: 28,
          right: 28,
          top: this.statusBarVp + 60,
          bottom: this.navIndicatorVp + 84
        })
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.nightMode ? THEME_BG_NIGHT : THEME_BG_DAY)
  }

  build() {
    Navigation() {
      Stack() {
        ReadPageComponent({
          controller: this.controller,
          readerCallback: (err: BusinessError, data: readerCore.ReaderComponentController) => {
            const same: boolean = data === this.controller;
            this.trace(`readerCallback code=${err?.code ?? 0} same=${same} disposed=${this.disposed}`);
            if (err && err.code !== 0) {
              hilog.error(0x0000, TAG, 'ReadPageComponent attach failed: %{public}s', `${err.code}`);
              this.errorText = '阅读视图初始化失败';
              this.isLoading = false;
              return;
            }
            this.unregisterPageShowListener();
            this.controller = data;
            ReaderSession.attach(data);
            if (this.disposed) {
              // 退页后才收到组件回调：仅注销监听，释放交由 ReaderSession 延迟任务统一处理
              try {
                data.off('pageShow', this.onPageShowCallback);
                this.trace('late controller detached');
              } catch (detachErr) {
                this.trace(`late controller detach failed: ${JSON.stringify(detachErr)}`);
              }
              return;
            }
            this.registerPageShowListener();
            this.controllerReady = true;
            const waiters: Array<() => void> = this.controllerWaiters;
            this.controllerWaiters = [];
            for (let i: number = 0; i < waiters.length; i++) {
              waiters[i]();
            }
          }
        })

        if (this.isLoading) {
          Column() {
            Text('排版中...')
              .fontSize(14)
              .fontColor('#7A746B')
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .backgroundColor(this.nightMode ? THEME_BG_NIGHT : THEME_BG_DAY)
        }

        if (this.errorText.length > 0) {
          Column({ space: 10 }) {
            Text(this.errorText)
              .fontSize(14)
              .fontColor('#B86B4B')
              .textAlign(TextAlign.Center)
              .padding({ left: 24, right: 24 })
            if (this.lastFilePath.length > 0) {
              Button('重试排版')
                .fontSize(13)
                .onClick(() => {
                  this.retryCurrentBook();
                })
            }
            Button('返回书架')
              .fontSize(13)
              .onClick(() => {
                this.getUIContext().getRouter().back();
              })
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .backgroundColor(this.nightMode ? THEME_BG_NIGHT : THEME_BG_DAY)
        }

        if (this.isScrollMode() && !this.isLoading && this.errorText.length === 0) {
          this.scrollReader()
        }

        // 菜单收起时铺一层全屏透明点击区：Transparent 模式自身响应点击但不阻塞下层
        // ReadPageComponent 的翻页手势；点击正文任意位置都能唤出顶栏与底栏
        if (!this.showMenu) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor(Color.Transparent)
            .hitTestBehavior(HitTestMode.Transparent)
            .onClick(() => {
              this.setMenuVisible(true);
            })
        }

        // 顶栏 / 底栏常驻，只用透明度显隐：沉浸材质不用每次打开重建，避免材质首帧闪出浅色底
        Column() {
          Column()
            .width('100%')
            .layoutWeight(1)
            .backgroundColor(Color.Transparent)
            .onClick(() => {
              this.closeMenu();
            })

          Column() {
            this.readerBar()
          }
          .opacity(this.showMenu ? 1 : 0)
          .translate({ y: this.showMenu ? 0 : 36 })
        }
        .width('100%')
        .height('100%')
        .hitTestBehavior(this.showMenu ? HitTestMode.Default : HitTestMode.BLOCK_DESCENDANTS)

        if (this.ttsActive && !this.showMenu) {
          Row({ space: 10 }) {
            Column({ space: 2 }) {
              Text(this.ttsLoading ? '正在加载下一章…' : (this.ttsPlaying ? '朗读中' : '朗读已暂停'))
                .fontSize(12)
                .fontWeight(FontWeight.Medium)
                .fontColor('#3D5A4C')
              Text(this.ttsPreview.length > 0 ? this.ttsPreview : `第 ${this.ttsProgress}/${this.ttsTotal} 段`)
                .fontSize(10)
                .fontColor('#7A746B')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Button(this.ttsPlaying ? '暂停' : '继续')
              .fontSize(12)
              .height(32)
              .padding({ left: 12, right: 12 })
              .backgroundColor('#3D5A4C')
              .fontColor('#FFFFFF')
              .enabled(!this.ttsLoading)
              .onClick(() => {
                this.toggleTts();
              })
            Button('停止')
              .fontSize(12)
              .height(32)
              .padding({ left: 12, right: 12 })
              .backgroundColor('#E5DFD4')
              .fontColor('#24221F')
              .onClick(() => {
                this.stopTts();
              })
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 8, bottom: 10 })
          .backgroundColor(this.panelBg())
          .position({ bottom: 0, left: 0 })
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.nightMode ? THEME_BG_NIGHT : THEME_BG_DAY)
    }
    // STACK 叠加于内容区上方，显隐标题栏不会挤压/下移正文；高度含状态栏，玻璃覆盖状态栏且按钮在状态栏下方
    .title({ builder: this.readerTopBar(), height: 56 + this.statusBarVp }, { barStyle: BarStyle.STACK })
    .hideBackButton(true)
    .hideTitleBar(false)
    .width('100%')
    .height('100%')
    .backgroundColor(this.nightMode ? THEME_BG_NIGHT : THEME_BG_DAY)
  }
}
