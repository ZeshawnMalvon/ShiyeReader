import { bookParser, readerCore, ReadPageComponent } from '@kit.ReaderKit';
import { common } from '@kit.AbilityKit';
import { display } from '@kit.ArkUI';
import { uiMaterial } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BookStore } from '../common/BookStore';
import { SourceEngine } from '../common/SourceEngine';
import { LegadoDom } from '../common/LegadoDom';
import { TtsSpeaker, TtsListener } from '../common/TtsSpeaker';
import { BookItem, BookSource, BookSourceType, ChapterItem, ReaderSettings } from '../model/Book';

const TAG: string = 'ShiyueReader';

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
  private controller: readerCore.ReaderComponentController = new readerCore.ReaderComponentController();
  private parser: bookParser.BookParserHandler | null = null;
  private catalog: bookParser.CatalogItem[] = [];
  private spineList: bookParser.SpineItem[] = [];
  private book: BookItem | null = null;
  private settings: ReaderSettings = {
    fontSize: 18,
    lineHeight: 1.9,
    nightMode: false,
    flipMode: '0',
    themeColor: 'rgba(245, 239, 227, 1)',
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
    themeColor: 'rgba(245, 239, 227, 1)',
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
  @State errorText: string = '';
  @State onlineChapters: ChapterItem[] = [];
  @State currentChapterIndex: number = 0;
  @State fontSize: number = 18;
  @State lineHeight: number = 1.9;
  @State nightMode: boolean = false;
  @State flipMode: string = '0';

  @State searchKeyword: string = '';
  @State searching: boolean = false;
  @State searchDone: boolean = false;
  @State searchStatus: string = '';
  @State searchResults: SearchHit[] = [];
  private searchTimedOut: boolean = false;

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
    if (data.state === readerCore.PageState.PAGE_ON_SHOW) {
      this.isLoading = false;
      if (this.book) {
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
    this.initReader();
  }

  private async initReader(): Promise<void> {
    this.controller.on('pageShow', this.onPageShowCallback);
    try {
      const params: Record<string, Object> = this.getUIContext().getRouter().getParams() as Record<string, Object>;
      const bookId: string = String(params['bookId'] ?? '');
      if (bookId.length === 0) {
        this.errorText = '缺少书籍参数';
        this.isLoading = false;
        return;
      }
      const books: BookItem[] = await BookStore.getBooks();
      const book: BookItem | undefined = books.find((item: BookItem) => item.id === bookId);
      if (!book) {
        this.errorText = '书籍不存在或已删除';
        this.isLoading = false;
        return;
      }
      this.book = book;
      this.bookTitle = book.title;
      this.settings = await BookStore.getSettings();
      this.fontSize = this.settings.fontSize;
      this.lineHeight = this.settings.lineHeight;
      this.nightMode = this.settings.nightMode;
      this.flipMode = this.settings.flipMode;
      this.syncReaderSetting();
      await this.loadTtsPrefs();

      let filePath: string = book.filePath;
      if (book.sourceType === BookSourceType.ONLINE) {
        filePath = await this.prepareOnlineChapter(book, book.progress.chapterIndex);
        this.onlineChapters = book.chapters;
        this.currentChapterIndex = book.progress.chapterIndex;
      }
      await this.openFile(filePath, book.progress.spineIndex, book.progress.domPos, false);
    } catch (err) {
      const msg: string = err instanceof Error ? err.message : '打开书籍失败';
      this.errorText = msg;
      this.isLoading = false;
      hilog.error(0x0000, TAG, 'aboutToAppear failed: %{public}s', msg);
    }
  }

  aboutToDisappear(): void {
    this.controller.off('pageShow', this.onPageShowCallback);
    if (this.speaker !== null) {
      this.speaker.release();
      this.speaker = null;
    }
    this.controller.releaseBook();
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

  private syncReaderSetting(): void {
    this.readerSetting.fontSize = this.fontSize;
    this.readerSetting.lineHeight = this.lineHeight;
    this.readerSetting.flipMode = this.flipMode;
    this.readerSetting.nightMode = this.nightMode;
    this.readerSetting.themeColor = this.nightMode ? 'rgba(28, 28, 30, 1)' : 'rgba(245, 239, 227, 1)';
    this.readerSetting.fontColor = this.nightMode ? '#C8C6C0' : '#24221F';
  }

  private async openFile(filePath: string, spineIndex: number, domPos: string, reload: boolean): Promise<void> {
    this.isLoading = true;
    this.errorText = '';
    try {
      const context: common.UIAbilityContext = BookStore.requireContext();
      if (reload) {
        this.controller.releaseBook();
      }
      if (this.book !== null && this.book.sourceType === BookSourceType.LOCAL && this.book.format === 'txt') {
        await BookStore.ensureTxtUtf8(filePath);
      }
      const initPromise: Promise<void> = this.controller.init(context);
      const handlerPromise: Promise<bookParser.BookParserHandler> = bookParser.getDefaultHandler(filePath);
      const result: [bookParser.BookParserHandler, void] = await Promise.all([handlerPromise, initPromise]);
      this.parser = result[0];
      this.catalog = this.parser.getCatalogList();
      this.spineList = this.parser.getSpineList();
      this.syncReaderSetting();
      this.controller.setPageConfig(this.readerSetting);
      this.controller.registerBookParser(this.parser);
      await this.controller.startPlay(spineIndex, domPos);
      this.captureLocalCover();
    } catch (err) {
      const msg: string = err instanceof Error ? err.message : '排版引擎加载失败';
      this.errorText = msg;
      this.isLoading = false;
      hilog.error(0x0000, TAG, 'openFile failed: %{public}s', msg);
    }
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
      await this.controller.startPlay(spineIndex, domPos);
      this.showMenu = false;
      this.panelMode = 'none';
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
      this.showMenu = false;
      this.panelMode = 'none';
    } catch (err) {
      const msg: string = err instanceof Error ? err.message : '章节加载失败';
      this.safeToast(msg);
    }
  }

  private async applySetting(): Promise<void> {
    this.syncReaderSetting();
    try {
      this.controller.setPageConfig(this.readerSetting);
    } catch (err) {
      hilog.error(0x0000, TAG, 'setPageConfig failed');
      this.safeToast('应用阅读设置失败');
    }
    this.settings.fontSize = this.fontSize;
    this.settings.lineHeight = this.lineHeight;
    this.settings.nightMode = this.nightMode;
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
      this.showMenu = false;
      this.panelMode = 'none';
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
    if (key === 'tts') {
      return active ? $r('app.media.ic_reader_tts_on')
        : (this.nightMode ? $r('app.media.ic_reader_tts_dark') : $r('app.media.ic_reader_tts'));
    }
    return active ? $r('app.media.ic_reader_settings_on')
      : (this.nightMode ? $r('app.media.ic_reader_settings_dark') : $r('app.media.ic_reader_settings'));
  }

  private toolColor(active: boolean): string {
    return active ? '#B86B4B' : this.textColor();
  }

  private toggleToolPanel(index: number): void {
    const key: string = index === 0 ? 'catalog' : (index === 1 ? 'search' : (index === 2 ? 'voice' : 'settings'));
    this.panelMode = this.panelMode === key ? 'none' : key;
  }

  private closeMenu(): void {
    this.showMenu = false;
    this.panelMode = 'none';
  }

  private panelBg(): string {
    return this.nightMode ? '#1C1C1E' : '#FFFFFF';
  }

  private textColor(): string {
    return this.nightMode ? '#C8C6C0' : '#24221F';
  }

  @Builder
  catalogPanel(): void {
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
      .layoutWeight(1)
      .width('100%')
    }
    .width('100%')
    .height('58%')
    .backgroundColor(this.panelBg())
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
        ForEach([1.6, 1.9, 2.2], (value: number) => {
          Button(`${value}`)
            .fontSize(12)
            .height(32)
            .backgroundColor(this.lineHeight === value ? '#3D5A4C' : '#E5DFD4')
            .onClick(() => {
              this.lineHeight = value;
              this.applySetting();
            })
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
            .backgroundColor(this.flipMode === '0' ? '#3D5A4C' : '#E5DFD4')
            .onClick(() => {
              this.flipMode = '0';
              this.applySetting();
            })
          Button('横滑')
            .fontSize(12)
            .height(32)
            .backgroundColor(this.flipMode === '1' ? '#3D5A4C' : '#E5DFD4')
            .onClick(() => {
              this.flipMode = '1';
              this.applySetting();
            })
        }
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceBetween)

      Row() {
        Text('夜间模式')
          .fontSize(14)
          .fontColor(this.textColor())
        Toggle({ type: ToggleType.Switch, isOn: this.nightMode })
          .onChange((isOn: boolean) => {
            this.nightMode = isOn;
            this.applySetting();
          })
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceBetween)
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 18, bottom: 20 })
    .backgroundColor(this.panelBg())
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
    .backgroundColor(this.panelBg())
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
          .backgroundColor(this.nightMode ? '#2C2C2E' : '#F1ECE3')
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
      .layoutWeight(1)
      .width('100%')
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
    }
    .width('100%')
    .height('62%')
    .padding({ top: 14 })
    .backgroundColor(this.panelBg())
  }

  @Builder
  toolItem(index: number, key: string, label: string): void {
    Column({ space: 3 }) {
      Image(this.toolIcon(key, this.panelMode === key))
        .width(22)
        .height(22)
        .objectFit(ImageFit.Contain)
      Text(label)
        .fontSize(11)
        .fontColor(this.toolColor(this.panelMode === key))
    }
    .width('100%')
    .height(64)
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  readerBar(): void {
    Tabs({ barPosition: BarPosition.End }) {
      TabContent() {
        Column() {
        }
        .width('100%')
        .height('100%')
      }
      .tabBar(this.toolItem(0, 'catalog', '目录'))

      TabContent() {
        Column() {
        }
        .width('100%')
        .height('100%')
      }
      .tabBar(this.toolItem(1, 'search', '搜索'))

      TabContent() {
        Column() {
        }
        .width('100%')
        .height('100%')
      }
      .tabBar(this.toolItem(2, 'tts', '听书'))

      TabContent() {
        Column() {
        }
        .width('100%')
        .height('100%')
      }
      .tabBar(this.toolItem(3, 'settings', '设置'))
    }
    .width('100%')
    .height(80)
    .backgroundColor(Color.Transparent)
    .barHeight(64)
    .barOverlap(true)
    .barBackgroundColor(Color.Transparent)
    .scrollable(false)
    .barFloatingStyle({
      adaptToHandedness: false,
      barBottomMargin: 16,
      maskHeight: 0,
      systemMaterial: new uiMaterial.ImmersiveMaterial({
        style: uiMaterial.ImmersiveStyle.THIN,
        colorInvert: true,
        interactive: true,
        lightEffect: {}
      })
    })
    .onTabBarClick((index: number) => {
      this.toggleToolPanel(index);
    })
  }

  build() {
    Stack() {
      ReadPageComponent({
        controller: this.controller,
        readerCallback: (err: BusinessError, data: readerCore.ReaderComponentController) => {
          this.controller = data;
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
        .backgroundColor(this.nightMode ? '#1C1C1E' : '#F5EFE3')
      }

      if (this.errorText.length > 0) {
        Column({ space: 10 }) {
          Text(this.errorText)
            .fontSize(14)
            .fontColor('#B86B4B')
            .textAlign(TextAlign.Center)
            .padding({ left: 24, right: 24 })
          Button('返回书架')
            .fontSize(13)
            .onClick(() => {
              this.getUIContext().getRouter().back();
            })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor(this.nightMode ? '#1C1C1E' : '#F5EFE3')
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
            this.showMenu = true;
          })
      }

      if (this.showMenu) {
        Column() {
          Column()
            .width('100%')
            .layoutWeight(1)
            .backgroundColor(Color.Transparent)
            .hitTestBehavior(HitTestMode.Block)
            .onClick(() => {
              this.closeMenu();
            })

          if (this.panelMode === 'catalog') {
            this.catalogPanel()
          }
          if (this.panelMode === 'settings') {
            this.settingPanel()
          }
          if (this.panelMode === 'voice') {
            this.voicePanel()
          }
          if (this.panelMode === 'search') {
            this.searchPanel()
          }
          this.readerBar()
        }
        .width('100%')
        .height('100%')
      }

      Column() {
        if (this.showMenu) {
          Row({ space: 10 }) {
            Button('< 书架')
              .fontSize(12)
              .height(30)
              .backgroundColor('transparent')
              .fontColor(this.textColor())
              .onClick(() => {
                this.getUIContext().getRouter().back();
              })
            Text(this.bookTitle)
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.textColor())
              .layoutWeight(1)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .width('100%')
          .padding({ left: 10, right: 14 })
        }
      }
      .width('100%')
      .height(this.showMenu ? 56 : 44)
      // Stack 内子组件默认居中，必须用 position 钉在顶部；align 只影响自身内容对齐
      .position({ top: 0, left: 0 })
      .backgroundColor(this.showMenu ? this.panelBg() : 'transparent')
      .systemMaterial(this.showMenu ? new uiMaterial.ImmersiveMaterial({
        style: uiMaterial.ImmersiveStyle.THIN,
        colorInvert: true,
        interactive: true,
        lightEffect: {}
      }) : undefined)
      // 收起态是空透明容器，默认命中测试可能跳过；显式 Block 保证顶部区域点得中
      .hitTestBehavior(this.showMenu ? HitTestMode.Default : HitTestMode.Block)
      .onClick(() => {
        this.showMenu = !this.showMenu;
        if (!this.showMenu) {
          this.panelMode = 'none';
        }
      })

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
    .backgroundColor(this.nightMode ? '#1C1C1E' : '#F5EFE3')
  }
}
