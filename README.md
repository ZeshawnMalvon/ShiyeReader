# 拾页 · Shiye Reader

面向手机的 HarmonyOS 阅读器。本地 TXT / EPUB 直接读，在线书源走 Legado（阅读 3.0）规则，界面用鸿蒙沉浸光感材质。

> 个人自用项目，未上架应用市场。

## 功能

- **书架**：导入本地 TXT / EPUB / MOBI / AZW / AZW3，记录阅读进度与章节缓存
- **编码识别**：BOM → 严格 UTF-8 → GB18030 逐级回退，中文 TXT 不乱码
- **在线书源**：兼容 Legado 书源 JSON，支持 CSS / XPath / JSONPath / Default 规则、`##` 净化替换、`{{}}` 模板与受限表达式
- **书源管理 / 校验**：批量导入、单条校验，逐项给出成功或失败阶段（超时 / 解析 / 空结果）
- **阅读界面**：底部悬浮光感工具条 —— 目录、搜索、听书、设置
  - 书内搜索：本地按章节遍历，在线从当前章向两侧扩展
  - 听书：系统离线语音（CoreSpeechKit），支持暂停、变速、换音色
- **外观**：沉浸光感（`ImmersiveMaterial` + 悬浮 TabBar），日间 / 夜间配色
- **崩溃日志**：设置页内置。捕获 JS 崩溃（`errorManager`）、未处理 Promise 拒绝与启动失败，保存在沙箱 `crash.log`，可展开堆栈、复制全部、清空；捕获崩溃后记录落盘并主动退出进程

## 说明与限制

- 在线书源规则引擎在端侧执行，**不运行 JavaScript**（ArkTS 禁 `eval`），含 `@js:` / `<js>` 的书源会在列表中标记「含JS」
- 部分书源（如登录型 JS 书源）由 `common/GuangyuAdapter.ets` 直连其 REST 接口适配，不依赖脚本引擎；账号密码仅保存在本机 Preferences
- 内置示例书源仅用于演示规则语法（`sample_sources.json`），不含真实站点；使用第三方书源请自行确认内容来源合法

## 工程结构

```
HarmonyReader/
├── AppScope/                      应用级配置（bundleName: com.shiyue.reader）
├── entry/src/main/ets/
│   ├── common/
│   │   ├── BookStore.ets          持久化、TXT 解码、书源解析合并
│   │   ├── LegadoDom.ets          HTML 解析与 CSS / XPath / Default 选择器
│   │   ├── LegadoRule.ets         Legado 规则求值、URL 模板、表达式
│   │   ├── SourceEngine.ets       搜索 / 目录 / 正文 / 校验调度
│   │   ├── GuangyuAdapter.ets     登录型书源直连适配
│   │   └── TtsSpeaker.ets         系统离线朗读
│   ├── components/SourceManager.ets  书源管理面板
│   ├── model/Book.ets             数据模型
│   └── pages/                     书架、发现、阅读、设置
├── sample_sources.json            Legado 书源模板
└── oh-package.json5
```

## 构建

环境：DevEco Studio 26.0.1（SDK 26.0.1），华为 Reader Kit（读取本地书籍依赖其 `bookParser`，需真机）。

```bash
export DEVECO_SDK_HOME="D:/Program Files/Huawei/DevEco Studio/sdk"
"D:/Program Files/Huawei/DevEco Studio/tools/node/node.exe" \
  "D:/Program Files/Huawei/DevEco Studio/tools/hvigor/bin/hvigorw.js" \
  --mode module -p product=default -p buildMode=debug assembleHap --no-daemon
```

产物位于 `entry/build/default/outputs/default/entry-default-unsigned.hap`，装机前需在 DevEco Studio 中配置自动签名。
