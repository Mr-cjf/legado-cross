# multi-role-reading：多角色阅读（多角色朗读）

| 字段 | 内容 |
| --- | --- |
| 需求标识 | multi-role-reading |
| 需求名称 | 多角色阅读：章节正文按句切分，区分旁白与 5 类固定音色并逐句归属朗读；角色名册与逐句改派按书持久化；自动下一章；角色着色 / 朗读语速 / 自动朗读下一章三项设置；本轮新增 App 自带多音色语音服务（Edge / OpenAI 兼容在线、离线 VITS 音色包、系统语音、静音四层候选链）与角色误抽修复（见 §11） |
| 绑定功能分支 | `feat/voice-services`（2027-01-02 实测 `git branch --show-current`；本轮自 `feat/multi-role-reading` 延续；原绑定 `backup/pre-integration-20260102` 已废弃并保留追溯） |
| 目标合并分支 | `main` |
| 需求状态 | 发版准备中 / 待合并（前序 PR #136 多角色阅读已实现；本轮语音服务与角色误抽修复已提交 `feat/voice-services` 并创建 PR（不合并）；目标版本 `1.0.44+46`；本地验证已通过：`flutter analyze` 0 issue、全量测试 689 通过 / 0 失败、Windows debug 构建与 exe 启动存活、Edge 真实合成、离线真实推理，详见 §11；Android/iOS 真机与桌面实际播放仍待验证） |
| 创建日期 | 2027-01-02 |
| 更新日期 | 2027-01-02 |

> 分支绑定核对（2027-01-02，本轮发版准备）：`git branch --show-current` 实测为 `feat/voice-services`；本轮语音服务（`speech/` 下 7 个新文件、`presentation/tts_service_sheet.dart` 及测试/文档/依赖）已提交到该分支。发版准备时 `git fetch` 发现 `origin/main` 前进到 `fbcb268`（`Merge pull request #145 from Mr-cjf/docs/release-1.0.43-auto`，pubspec `1.0.43+45`，v1.0.43 已发布），本分支已 rebase 到该提交，版本号按实际基线 `1.0.43+45` 升为 `1.0.44+46`（patch+1 / build+1）。历史绑定记录（前序 `feat/multi-role-reading`，`ba25bf3`，`1.0.39+41`）见「依赖与待确认事项」。

## 背景与目标

用户是在手机与桌面上阅读网络小说的读者。文字阅读目前只能看，没有朗读能力；系统语音只有单一音色，即使朗读也无法区分旁白与对白，角色对白容易听混；对白归属错误时没有人工纠正入口，也无法按书记住。

本分支完成后：在文字阅读中按句朗读整章，旁白与角色按 5 类固定音色（旁白 / 男声 / 女声 / 童声 / 年长）朗读；角色名册、音色选择与逐句改派对每本书持久化保存；语速、自动下一章与角色着色可在设置页与朗读面板中调整；系统语音不可用时降级为静音跟读（只高亮/推进不发声），不阻断阅读。

**竞品结论简述**（仅设计参考，未复制任何代码或素材，见设计稿 §2.1）：

| 来源 | 借鉴点 | 本稿取舍 |
| --- | --- | --- |
| Readest · 多角色朗读 | 阅读页内朗读控制条，播放/暂停/停止与当前句同步高亮 | 控制收进独立面板（手机底部弹层、桌面右侧栏），进度以句为单位 |
| ElevenReader · Character Voices | 每个角色绑定音色标签，当前句归属可视化、可一键切换说话人 | 角色行「名字 + 音色封签 + 音色选单」，补「改派这句」单句纠偏；只用本机系统语音 5 类固定音色，不引入云端音色库 |
| legado-with-MD3 PR #2371 | 按句切分、上一句/下一句、语速控制与设置联动 | 采用 0.5–2.0 语速（步进 0.05）与「自动下一章」开关；不照搬其播放器页面，不抄 GPL 代码 |
| 番茄 / 七猫 / 讯飞 / 喜马拉雅（国内听书形态） | 按句推进、自动续章、多音色朗读体验作为产品口径参考 | 只取形态参考，不接入其任何服务或音色资源 |

## 交付范围

包含：

- **纯 Dart 底座** `apps/reader/lib/features/reader/speech/`（8 个文件，全部已随 `ba25bf3` 提交）：`cast_models.dart`、`speech_segmenter.dart`、`cast_resolver.dart`、`cast_store.dart`、`tts_engine.dart`、`flutter_tts_engine.dart`、`speech_controller.dart`、`speech_colors.dart`（角色调色板：6 色循环，浅色深色两套，按角色在名册中的序号固定取色）。
- **设置**：`ReaderSettings` 新增 `castTint`（默认 `false`）、`speechRate`（默认 `1.0`，区间 `0.5–2.0`）、`speechAutoNextChapter`（默认 `true`）；设置页「外观与阅读」分组新增「多角色阅读」分区（`settings_preferences_section.dart`：角色着色开关、朗读语速滑块、自动朗读下一章开关）。
- **阅读页接线**（`reader_page.dart`）：文本菜单第 3 个按钮「多角色朗读」（key `reader-speech-button`）、`SpeechPanel`（手机/平板底部弹层最大宽 620、最大高 86%；桌面 ≥1200 右侧栏宽 316）、装配 `CastStore` + `SpeechController(systemEngine: FlutterTtsEngine())`、自动下一章回调、生命周期暂停、退出/手动切章停止、角色名册预加载；**正文当前句高亮、角色着色（`castTint`）消费、小进度行朗读版、自动翻页（分页跳到当前句所在页 / 滚动模式把当前句滚入视口）已实现**。
- **朗读面板**（`presentation/speech_panel.dart`）：播放/暂停/继续/停止/上一句/下一句、句进度、语速滑块、自动下一章开关、引擎状态行、旁白行 + 角色列表（改音色 / 试听 / 编辑 / 添加）、当前句卡片与「改派这句」下拉、角色编辑弹层及校验。
- **依赖与平台配置**：`flutter_tts ^4.2.5`（MIT，在 `pubspec.yaml` / `pubspec.lock`）；`THIRD_PARTY_NOTICES.md` 登记；`AndroidManifest.xml` 补 `TTS_SERVICE` `<queries>`；macOS / Windows 插件注册文件已更新。
- **设计稿**：`docs/design/modu-ui-handoff/multi-role-reading/index.html` + `README.md`（18 项验收清单、组件与实现映射、§8 待确认项；注明用户已授权直接实现）。
- **测试**：`apps/reader/test/features/reader/` 下 11 个多角色测试文件：`speech_segmenter_test.dart`、`cast_resolver_test.dart`、`cast_store_test.dart`、`speech_controller_test.dart`、`tts_engine_test.dart`、`flutter_tts_engine_test.dart`、`reader_speech_panel_test.dart`、`reader_speech_reading_test.dart`、`reader_chrome_layout_test.dart`、`settings_preferences_test.dart`、`reader_settings_test.dart`。
- **文档**：本需求文档、`docs/versions/README.md` 索引登记、`docs/platform-matrix.md` 多角色阅读/朗读验收状态。

明确排除：

- ~~不引入云端 TTS、在线音色库、账号登录或网络请求~~（**原口径，本轮已按用户要求调整**：新增 App 自带多音色语音服务——Edge 在线合成、OpenAI 兼容 TTS 与离线 VITS 音色包，见 §11；仍不做声纹识别或模型训练，仍**严禁以中性字（他/她等）做性别启发**，归属只看「X 说/道/问/答/喊…」等规则、角色名/别名与称呼词启发）。
- 不修改书源解析、下载、应用更新、内置 dsh、阅读分页引擎等既有能力；不抄 GPL 代码（legado-with-MD3 PR #2371 仅作设计参考）。
- Linux 无 `flutter_tts` 插件实现，不提供真实语音，运行时降级静音跟读，不视为缺陷。
- 正文当前句高亮、角色着色（`castTint`）的正文消费、小进度行朗读版与自动翻页**已实现**并随 `ba25bf3` 提交（见「功能与行为」§8）。
- 本轮未做真机/桌面构建与实际语音验收；单测 mock 不等同真机验证。

## 功能与行为

> 行号为 2027-01-02 在 `ba25bf3` 上核对的值（`apps/reader/lib/features/reader/` 相对路径），可能随后续改动偏移；以文件与符号名为准。此前文中「HEAD `d011410` / 工作区未跟踪」的标注已随 `ba25bf3` 提交全部落地。

### 1. 模型与默认音色池（`speech/cast_models.dart`）

- 音色种类 `VoiceKind`（`:7`）：`narrator` / `maleAdult` / `femaleAdult` / `child` / `elder`；角色性别 `CastGender`（`:10`，仅展示与手动编辑，不直接决定音色）。
- `VoiceProfile`（`:13`）：`id`、`label`、`pitch`（音高倍率）、`rateMul`（语速倍率）；默认音色池 `kDefaultVoices`（`:51-57`）5 档：旁白（pitch 1.0 / rateMul 1.0）、男声（0.88 / 1.0）、女声（1.12 / 1.0）、童声（1.30 / 1.05）、年长（0.78 / 0.92）；`voiceById` / `defaultVoiceFor`（`:60-68`）未知 id 回退旁白。
- `CharacterProfile`（`:119`）、`SpeechSegment`（`:249`）、`CastOverride`（`:359`）、`CastDocument`（`:442`）；上限 `maxCharacters = 60`（`:452`）、`maxOverrides = 200`（`:453`），超出裁掉最旧记录；`fnv1a32OfRange`（`:688`）为段落文本计算 FNV-1a 校验值。
- 文件不依赖 Flutter 与 IO，JSON 解析对损坏/类型不符数据保持容错，不抛异常（`:1-4`）。

### 2. 章节切句（`speech/speech_segmenter.dart`）

- `SpeechSegmenter.segment`（`:39`）把章节 `normalizedContent` 切分为按 `start` 升序、不重叠的片段；`start`/`end` 为输入字符串的 **UTF-16 偏移**，区间 `[start, end)` 可直接用 `content.substring(start, end)` 还原（`:3-4`）。
- 规则（`:6-12`）：按 `\n` 分段（不覆盖换行符）；段内同段闭合的配对引号（「」、“”、『』、`"…"`、`'…'`）识别为对白块，未闭合开引号不算对白；对白与旁白块按句末标点（。！？；…!? 及连续标点与右引号）切句；单句超过 `longSentenceLimit = 200`（`:22`）在逗号/顿号/分号处二次切分，子句仍超过 `hardCutLimit = 400`（`:25`）时硬切。

### 3. 对白归属与角色名册（`speech/cast_resolver.dart`）

- `CastResolver.analyze`（`:35-69`）：先 `SpeechSegmenter.segment` 切分 → 扫描「{2~6 汉字名} + 说话动词」（`说/道/问/答/喊…`）抽取候选角色（同章 ≥2 次或出现在「X说：」/引号后紧随等明确归属位置才入册，每章/合计上限 60）→ 已有角色的 kind/gender/voiceId 保留用户设定，只补新角色 → 对白段命中 override（章节 + 起止偏移 + FNV-1a hash 全等）优先，置信度 1.0（`:49-55`）；旁白段 `speakerId = null`、置信度 0（`:56-59`）；对白段在前 30 字符（`_preWindow = 30`，`:22`）内找最近的「角色名/别名 + 说话动词」（最长匹配）、后 12 字符（`_postWindow = 12`，`:23`）内找紧随的归属，或引号内「X说：……」；命中置信度 ≥0.8，未确定时 `speakerId = null`、置信度 0.3（`:29-34`、`:60-64`）。称呼词启发用于归属；**不做中性字性别启发**。
- `resolveVoice`（`:73-80`）：`null`/旁白 → narrator；角色 `voiceId` 非空 → 该音色，否则按 `kind` 取默认音色；未知 id 回退旁白。

### 4. 角色文档持久化（`speech/cast_store.dart`）

- 以 `reader.cast.v1.<bookId>` 为键存 JSON；`load` 对缺失/损坏/类型不符的数据返回空文档或忽略坏项，不抛异常；`save` 写回最新角色名册与 override（含 `fnv1a32` 校验值），随阅读存储持久化。

### 5. 引擎抽象与系统语音适配（`speech/tts_engine.dart`、`speech/flutter_tts_engine.dart`）

- `SpeechEngineKind`（`tts_engine.dart:10-16`）：`systemVoice` / `silentFollow`；`TtsEngine` 接口（`:19-38`）：`kind`、`isAvailable()`、`speak({text, pitch, rate, onDone})`、`stop()`、`dispose()`。
- `SilentTtsEngine`（`tts_engine.dart:42-60`）：不发声，按文本长度估算时长（每字符约 180ms / rate，夹在 350ms–12s），Timer 到点调用 `onDone`，用于无系统语音时仍能跟读高亮与自动翻页（`:40-49`）。
- `FlutterTtsEngine`（`flutter_tts_engine.dart:21-70`）：基于 `flutter_tts ^4.2.5`；中文语音探测：不调用部分平台未实现的 `isLanguageAvailable`，改用 `setLanguage('zh-CN')` / `setLanguage('zh')`（返回 1 为成功），都失败时用 `getLanguages` 是否含中文兜底（`:59-64`）；探测结果与并发探测共享/缓存（`:43-50`），默认整体超时 3 秒（`:24`）；任何异常/超时（含 `MissingPluginException`）返回 `false`（`:59`）。
- 语速映射 `mapSpeechRate = (rate * 0.5).clamp(0, 1)`（0.5–2.0 → 0.25–1.0）；音高由 `VoiceProfile.pitch` 传入；完成信号由平台 completion 回调驱动，不依赖 `speak()` 返回的 Future（各平台 stop 语义不一致）；每次 speak / stop / dispose 递增代际 token，旧句迟到回调被丢弃（`:3-12`、`:36-50`）；speak 两次尝试都失败时抛出 `StateError` 交 `SpeechController` 的 try/catch 复位状态机为 `idle` 并提示，其余平台异常吞掉，不把用户文本写入日志（`:9-11`）。

### 6. 朗读状态机（`speech/speech_controller.dart`）

- `SpeechPlaybackState`（`:17`）：`idle` / `playing` / `paused` / `buffering`。构造参数（`:31-46`）：`castStore`、`bookId`、`resolver`、`systemEngine`、`fallbackEngine`（默认 `SilentTtsEngine`）、`initialRate`、`initialAutoNextChapter`；`engineKind` 默认按 `systemEngine?.kind ?? SpeechEngineKind.silentFollow`。
- 公开状态（`:83-108`）：`state`、`isPlaying`、`engineKind`、`statusMessage`、`cast`、`segments`、`chapterIndex`、`currentIndex`、`currentSegment`、`rate`、`autoNextChapter`、`hasContent`。
- 策略（`:21-29`）：`pause` 递增 generation 并停止引擎、保留 `currentIndex`；`resume` 从当前句开头重播；`setRate` 不打断当前句，新语速从下一句起生效；`overrideSpeaker` / `updateCast` 只更新数据不重播当前句（当前句用旧音色播完，新音色从下一句生效，被 next/previous/jump 重播时用新音色）；`previewVoice` 不改变 state/currentIndex，若当时正在播放，试听结束后重播当前句。
- 控制 API：`start`（`:131`）、`pause`（`:217`）、`resume`（`:227`）、`stop`（`:242`）、`nextSentence`（`:251`）、`previousSentence`（`:264`）、`jumpToSegment`（`:270`）、`setRate`（`:276`）、`setAutoNextChapter`（`:285`）、`overrideSpeaker`（`:298`）、`updateCast`（`:329`）、`previewVoice`（`:342`）；`voiceFor`（`:115`）、`rateForVoice`（`:124`）把当前语速与音色 `rateMul` 相乘并夹在 0.5..2.0。
- 回调：`onRequestChapter`（`:74`）本章读完且 `autoNextChapter` 为 true 时请求加载下一章（页面加载完成后调用 `start` 继续）；未注册时读完置 `idle`（`_finishChapter`，`:437`）；`onCurrentSegmentChanged`（`:77`）当前句变化时回调（start 定位、自动推进、next/previous/jump）。

### 7. 设置项与设置页（`data/reader_settings.dart`；`presentation/settings_preferences_section.dart`）

- `ReaderSettings` 三字段（`reader_settings.dart:209-211` 默认值，`:360` 字段，`:456` `copyWith`，`:487` `toJson`，`:583` `fromJson`，`:614` `==`）：`castTint`（默认 `false`）、`speechRate`（默认 `1.0`，`minSpeechRate = 0.5`、`maxSpeechRate = 2.0`，回读时 `isFinite` 校验并 clamp）、`speechAutoNextChapter`（默认 `true`）。
- 设置页「外观与阅读」分组新增「多角色阅读」分区（`settings_preferences_section.dart:274-307`）：角色着色开关（行/开关键 `castTintRowKey` / `castTintSwitchKey`，`:132-137`；状态文案「开启/关闭」）、朗读语速滑块行（`speechRateRowKey` / `speechRateSliderKey` / `speechRateValueKey`，`:138-146`；滑块实现 `:610-690`，区间 0.5–2.0、步进 0.05）、自动朗读下一章开关（行键定义同区，状态「开启/关闭」）。三项与阅读页朗读面板共用同一份设置，重复进入保持。

### 8. 阅读页接入（`presentation/reader_page.dart`）

- 文本菜单新增第 3 个 `_ChromeButton`「多角色朗读」：key `reader-speech-button`（`:3292-3302`），图标 `Icons.record_voice_over_rounded`、tooltip「多角色朗读」、48px；激活态 = 桌面侧栏打开（`_isDesktop && _speechSideOpen == true`）或正在播放。
- 面板形态（`:1902-1969`）：桌面宽度 ≥1200 为右侧栏（`_speechSideOpen`，宽 316，见 `:2202-2215`），其余为底部弹层（`showModalBottomSheet`，最大宽 620、最大高 86%，与样式面板一致）；桌面侧栏与弹层都承载 `SpeechPanel`（`:1949-1959`、`:1972-1981`）；焦点归还 `_restoreFocus`（`:1667-1680`、`:1891-1900`）。
- 装配（`:299-309`）：`CastStore(widget.controller.storage)` 与 `SpeechController(castStore: _castStore, bookId: ..., systemEngine: FlutterTtsEngine(), initialRate: _settings.speechRate, initialAutoNextChapter: _settings.speechAutoNextChapter)`，监听 `_onSpeechChanged`；设置变化同步 `_syncSpeechSettings`（`:1993-2000`，`setRate` / `setAutoNextChapter`）；角色名册预加载 `_ensureSpeechCastLoaded`（`:2052-2068`）。
- 播放起点与自动下一章：`_startSpeechFromCurrent`（`:2003-2023`）从当前章/当前阅读位置开始；`_onSpeechRequestChapter` / `_continueSpeechOnChapter`（`:2024-2047`）停止当前朗读、加载下一章（`forSpeech: true`）后 `start(chapterIndex: next, content: ...)`；切章时非朗读流程会先 `stop`（`:629-637`）；退出、销毁、切后台生命周期暂停（`:407`、`:466`、`:486-488`、`:508`、`:1371`）。
- **当前句高亮与角色着色（已接入）**：`_onSpeechChanged`（`:2112`）触发重建后由 `_speechDecorations`（`:2238`）计算高亮范围与对白角色色；`_speechCurrentSegment`（`:2209`）在播放/暂停且章节一致时返回当前句；`_ReadingDecorations`（`:5546`）按高亮与着色切分 spans（`:5582`、`:5687`）。`castTint` 开启时即使未朗读也按当前正文分析展示段着色（`_rebuildDisplaySegments`，`:2054`；`_loadDisplayCast`，`:2076`）；着色只凭 `speakerId != null`，旁白/未归属不着色；颜色来自 `speech/speech_colors.dart`。
- **小进度行朗读版（已接入）**：`_speechProgressLabel`（`:2224`）生成「角色名 · 当前句节选」（去换行，超过 14 字截断），朗读中显示于底部小进度行左侧；停止/切章回退为章节名。
- **自动翻页（已接入）**：`_handleSpeechSegmentChanged`（`:2137`）在当前句变化时调用 `_pageToSpeechSegment`（`:2152`，分页模式当前句不在可见跨页时跳到其所在页并同步进度偏移）或 `_scrollSpeechSegmentIntoView`（`:2180`，滚动模式按字符比例把当前句滚入视口）。

### 9. 朗读面板（`presentation/speech_panel.dart`）

- 面板容器：`SpeechPanel`（`:32`），根键 `speech-panel`（`:70`）、关闭按钮 `speech-close-button`（`:129`）。
- 播放控制：播放 `speech-play-button`（`:242`）、暂停 `speech-pause-button`（`:210`）、继续 `speech-resume-button`（`:218`）、缓冲 `speech-buffering-button`（`:226`）、上一句 `speech-prev-button`（`:262`）、下一句 `speech-next-button`（`:274`）、停止 `speech-stop-button`（`:284`）；句进度文案 `speech-progress-label`（`:295`）。
- 语速与续章：语速滑块 `speech-rate-slider`（`:349`）、数值 `speech-rate-value`（`:374`）；自动下一章开关 `speech-auto-next-switch`（`:430`）与说明 `speech-auto-next-hint`（`:405`）。
- 引擎状态：`speech-engine-label`（`:172`）与 `speech-status-message`（`:188`）（系统语音 / 静音跟读 · 本机无可用中文语音及原因说明）。
- 角色与音色：添加角色 `speech-add-character`（`:455`）、旁白行 `speech-narrator-row`（`:482`，固定音色、仅可试听）、试听旁白 `speech-preview-narrator`（`:520`）、无角色空态 `speech-cast-empty`（`:542`）；角色编辑弹层 `_CharacterDialog`（`:1026-1215`），字段键 `speech-character-name`（`:1129`）、`speech-character-aliases`（`:1144`），校验错误 `speech-character-error`（`:1185`），取消/保存 `speech-character-cancel`（`:1199`）/ `speech-character-save`（`:1208`），保存逻辑 `_save`（`:1070`）。
- 当前句卡片：`speech-current-card`（`:773`、`:802`）、空态 `speech-current-empty`（`:778`）、角色标签 `speech-current-speaker`（`:814`）、改派下拉 `speech-assign-dropdown`（`:838`）、当前句文本 `speech-current-text`（`:873`）。
- 说明：设计稿中「面板内角色着色开关」在当前实现中未出现在 `SpeechPanel`（`castTint` 仅设置页可改），见「依赖与待确认事项」。

### 10. 平台与降级

- `flutter_tts 4.2.5` 插件实现的平台：Android / iOS / macOS / Windows / Web；**无 Linux 实现**（`plugin.platforms` 未声明 `linux`，见 `THIRD_PARTY_NOTICES.md:114`）。
- Linux 或无可用中文语音时：`FlutterTtsEngine.isAvailable()` 返回 `false`（任何异常/超时/缺少插件都为 `false`），`SpeechController` 降级为兜底 `SilentTtsEngine` 静音跟读——只按估算时长推进当前句与自动下一章，不发声、不弹阻断对话框。
- `AndroidManifest.xml:63-72` 的 `<queries>` 已补 `android.intent.action.TTS_SERVICE`（Android 11+ 包可见性要求）；`THIRD_PARTY_NOTICES.md:106-119` 已登记 MIT 许可、传递依赖（仅 Flutter SDK）、Android Kotlin stdlib 与 Windows 构建期 NuGet 说明。
- 端状态见 `docs/platform-matrix.md`「多角色阅读 / 朗读验收」一节：离线测试与 analyze 已验证；真机/桌面运行与真实语音待验证。

### 11. 语音服务（App 自带多音色 TTS）与角色误抽修复（本轮，`feat/voice-services`，已提交待合并）

**背景**：用户反馈（1）静音跟读没有声音（系统语音不可用时只高亮推进）；（2）朗读面板没有语音服务入口与选择 UI；（3）角色名误抽，例如「黄结实的脖子」被登记为角色；（4）希望 App 自带多音色语音服务，可在线选音色、也可离线使用。本轮在 PR #136 多角色阅读基础上补齐。

**交付范围 / 功能与行为**：

| 能力 | 实现与行为 |
| --- | --- |
| 在线 · Edge TTS | `speech/voice_catalog.dart`：14 个中文音色（zh-CN 8 / zh-HK 3 / zh-TW 3，`:45`）；`speech/edge_tts_client.dart` 自研 WSS / SSML / 分片 / 重试 / 帧解析，免 Key；v2 Sec-MS-GEC 令牌与 rany2 `drm.py` 逐字节一致，**真实合成已验证**：zh-CN-XiaoxiaoNeural 18288 B / ≈1.78 s、zh-CN-YunxiNeural 20448 B / ≈1.95 s；边缘客户端测试 14/14；空分片重试/报错 |
| 在线 · OpenAI 兼容 TTS | `speech/openai_tts_client.dart`：baseUrl / model / API key；key 存 `FileModelCredentialsStore`（ref `TTS_OPENAI_API_KEY`，`tts_settings.dart:33`），本机明文 JSON，UI 有提示 |
| 在线播放 | `speech/online_tts_engine.dart`：audioplayers 6.8.1 播放、`tts_cache` 200 MB LRU 缓存、在线缓存键区分 baseUrl/model、代际 token 丢弃迟到回调、`onDone`/`onError` 仅触发一次 |
| 设置与路由 | `speech/tts_settings.dart`：设置键 `reader.tts.settings.v1`（`:143`），`TtsServiceSettings` 含 provider（`edge`/`openaiCompatible`/`offline`/`system`）、`onlineConsent`、`openaiBaseUrl`/`openaiModel`/`openaiApiKeyRef`、`offlinePackId`；`speech/speech_controller.dart` 新构参数 `onlineEngine`/`offlineEngine`/`initialServiceSettings`，默认 provider=system；**未同意隐私时强制路由到系统语音/静音**（consent 强制路由）；候选链 online→offline→system→silent，失败时在当前句沿链重播一次并给中文 `statusMessage`；看门狗余量 edge 70 s / openai 35 s / offline 30 s；试听（preview）用固定文案并带看门狗；voiceId 透传（`VoiceProfile.id` 支持 `edge:` / `openai:` 前缀） |
| 离线语音 | `speech/offline_voice_store.dart`：`kOfflineVoicePacks` 登记 sherpa-onnx-vits-zh-ll（5 说话人中文 VITS，发布包 `118,810,709` 字节约 113 MB，sha256 `f7393d1bbc59709d5f52ea76cd5bceeec62f6a29f9c1f79ff64b4c15ec841f3a`，`:62-79`），Isolate 解压 tar.bz2/gz、sha256 校验、安装/删除/进度；路径规范化与解压上限；`speech/offline_tts_engine.dart`：`SherpaOfflineTtsRuntime` 在后台 isolate 加载 sherpa_onnx 2.0.4（load 失败重试、isolate kill、请求超时），speakerId 映射 narrator0 / male1 / female2 / child3 / elder4，离线自定义音色按 hash 分散 speaker，WAV 缓存 LRU 200 MB 与播放；**真实离线推理已验证**（见「验收标准」）；Web 不支持 |
| 语音服务 UI | `presentation/tts_service_sheet.dart`：语音服务面板（服务选择、隐私同意确认（正文发往第三方）、OpenAI 配置、离线包下载/删除/选择、重新检测、错误提示）；`presentation/speech_panel.dart` 新增「语音服务」入口与服务名显示、在线音色下拉；`presentation/reader_page.dart` 装配 Online/Offline/FlutterTtsEngine 与 TtsSettingsStore，并打开面板/侧栏；重开阅读页时检测语音服务设置/同意状态变化 |
| 角色误抽修复 | `speech/cast_resolver.dart`（`a5134f7`）：候选名限 2–4 汉字、禁虚词/结构助词、前边界、去副词尾、误抽清理、停用词扩充；复现「黄结实的脖子」不入册等 8 例（含「黄结实的脖子」不抽） |

**新增 / 修改文件清单**：

- 新增（已提交）：`apps/reader/lib/features/reader/speech/` 下 `voice_catalog.dart`、`edge_tts_client.dart`、`openai_tts_client.dart`、`online_tts_engine.dart`、`offline_voice_store.dart`、`offline_tts_engine.dart`、`tts_settings.dart`；`apps/reader/lib/features/reader/presentation/tts_service_sheet.dart`。
- 新增测试（8 个，`apps/reader/test/features/reader/`）：`voice_catalog_test.dart`、`edge_tts_client_test.dart`、`openai_tts_client_test.dart`、`online_tts_engine_test.dart`、`offline_voice_store_test.dart`、`offline_tts_engine_test.dart`、`tts_settings_test.dart`、`tts_service_ui_test.dart`（`_edge_probe_tmp_test.dart` 为临时探针，不属交付）。
- 修改（已提交）：`speech/speech_controller.dart`、`speech/cast_models.dart`、`speech/tts_engine.dart`、`speech/flutter_tts_engine.dart`、`speech/cast_resolver.dart`（误抽防护已提交 `a5134f7`）、`presentation/speech_panel.dart`、`presentation/reader_page.dart`、`test/features/reader/speech_controller_test.dart`。
- 依赖与登记：`apps/reader/pubspec.yaml` 新增 `audioplayers ^6.8.1`（MIT）、`sherpa_onnx ^2.0.4`（Apache-2.0），`archive ^3.6.1`（MIT，既有）；`pubspec.lock` 与平台插件注册文件（Windows/Linux `generated_plugin*`、macOS `GeneratedPluginRegistrant.swift`）随依赖更新；`THIRD_PARTY_NOTICES.md:209-215` 已登记三项依赖及其传递项。

**验收标准（离线命令，在 `apps/reader` 目录，`--no-pub`）**：

```bash
flutter analyze --no-pub
flutter test --no-pub test/features/reader/voice_catalog_test.dart test/features/reader/edge_tts_client_test.dart test/features/reader/openai_tts_client_test.dart test/features/reader/online_tts_engine_test.dart
flutter test --no-pub test/features/reader/offline_voice_store_test.dart test/features/reader/offline_tts_engine_test.dart test/features/reader/tts_settings_test.dart test/features/reader/tts_service_ui_test.dart test/features/reader/cast_resolver_test.dart test/features/reader/speech_controller_test.dart test/features/reader/reader_speech_panel_test.dart
```

- [x] 本轮离线测试：A1 78 项、A2 92 项、A3 17 项、B 7+13 项（各子任务报告）；**全量 `flutter test --no-pub`：689 通过 / 0 失败**（发版前复核）。
- [x] `flutter analyze --no-pub` 全量复核：**No issues found**。
- [x] 真实在线语音（Edge）：v2 Sec-MS-GEC 令牌与 rany2 `drm.py` 逐字节一致，真实合成成功——zh-CN-XiaoxiaoNeural 18288 B / ≈1.78 s、zh-CN-YunxiNeural 20448 B / ≈1.95 s；边缘客户端测试 14/14。OpenAI 兼容客户端仅有离线单测，真实 key 与供应商侧未验证。
- [x] 真实离线推理：sherpa_onnx 2.0.4 Windows 原生库加载 sherpa-onnx-vits-zh-ll（118,810,709 B，sha256 见上）load 671 ms；sid0 WAV 2.370 s RMS 1503，sid1 2.056 s RMS 1618（均非静音）。**仅在独立探测中验证推理**，未在应用内实测播放；本机 system32 有旧 `onnxruntime.dll` 1.17.1，应用打包 DLL 位于 exe 同目录优先，本次未在应用内实测。
- [x] Windows debug 构建：`flutter build windows --debug` 成功（33.4 s）；`legado_cross.exe` 启动后 18 s 存活（窗口标题「映想」）后关闭。
- [ ] 真机与实际发声：Android/iOS 真机运行与 audioplayers 实际播放**未验证**（本机无 Android 设备/模拟器）；Windows SAPI 中文语音不可选；桌面端应用内实际播放**待验证**。

**待验证 / 风险**：

1. **Edge 非官方端点风险**：v2 令牌问题已修复并经真实合成验证（见上），但 WSS / SSML 与 `Sec-MS-GEC` 令牌机制仍属非官方端点，随时可能被调整、限流或封禁。
2. **模型权重许可**：`sherpa-onnx-vits-zh-ll` 模型权重本身的训练数据与发布许可未单列登记（`THIRD_PARTY_NOTICES.md` 目前仅登记 `sherpa_onnx` 包 Apache-2.0），上线前需确认。
3. **真机未验**：本机无 Android 设备/模拟器、Windows SAPI 中文语音不可选；Android/iOS 真机实际运行、audioplayers 播放、播放完成回调、看门狗超时在真实设备上的表现均未实测；离线推理只在独立探测中验证，未在应用内实测。
4. **离线包体积与内存**：约 113 MB（118,810,709 字节）下载、解压与后台 isolate 加载模型的内存峰值未在低端设备实测。
5. **Web 不支持离线**：离线引擎仅移动/桌面原生路径，Web 端不提供离线音色包；其余平台行为差异未逐端实测。
6. **密钥存储**：OpenAI 兼容 API key 存于 `FileModelCredentialsStore` 的本机明文 JSON，无系统钥匙串保护（UI 已提示）。
7. **本机旧 ORT**：本机 `system32` 存在旧 `onnxruntime.dll` 1.17.1；应用打包的 DLL 位于 exe 同目录优先加载，但本次未在应用内实测离线推理。

**关联文档**：本轮设计稿 `docs/design/modu-ui-handoff/multi-role-reading/README.md`（与 `index.html`）已补「语音服务」部分（朗读面板语音服务摘要卡、语音服务设置面板：在线语音总开关、隐私同意、OpenAI 配置、离线包管理、重开检测）——见 [multi-role-reading 交接稿](../../design/modu-ui-handoff/multi-role-reading/README.md)；实现与测试文件见上；依赖许可登记见 [THIRD_PARTY_NOTICES.md](../../../THIRD_PARTY_NOTICES.md:209-215)。

## 阶段成果

| 阶段 | 内容 | 状态 |
| --- | --- | --- |
| 阶段一：数据底座 | `cast_models.dart`、`speech_segmenter.dart`、`cast_resolver.dart`、`cast_store.dart` 与 `reader_settings.dart` 三字段；单测 `speech_segmenter_test` / `cast_resolver_test` / `cast_store_test` / `reader_settings_test` 共 114 项全绿（据实现验证报告） | 已落地（随 `ba25bf3` 提交） |
| 阶段二：引擎与状态机 | `tts_engine.dart`、`flutter_tts_engine.dart`、`speech_controller.dart`；`tts_engine_test` + `speech_controller_test` 26 项全绿；`flutter_tts_engine_test` 28 项全绿 | 已落地（随 `ba25bf3` 提交） |
| 阶段三：设置页与阅读页接入 | `settings_preferences_section.dart` 新增「多角色阅读」分区；`reader_page.dart` 接入入口、面板、装配与生命周期；`reader_speech_panel_test` 3/3、`reader_chrome_layout_test` 3/3、`settings_preferences_test` 19/19、`reader_settings_test` 58/58、`speech_controller_test` + `tts_engine_test` + `flutter_tts_engine_test` 54/54，C1 合计 137 pass / 0 fail；设置页测试 77 项 + 回归 22 项通过；`flutter analyze --no-pub`：No issues found | 已落地（随 `ba25bf3` 提交） |
| 阶段四：文档 | 本需求文档、`docs/versions/README.md` 索引一行、`docs/platform-matrix.md` 多角色阅读/朗读验收一节 | 本次完成 |
| 正文阅读呈现（已收尾） | 正文当前句高亮、角色着色（`castTint`）消费、小进度行朗读版、自动翻页已实现并随 `ba25bf3` 提交；设计稿 §8 待确认项仍待用户确认 | 已落地（离线验证） |
| 发版（进行中） | 功能分支 `feat/multi-role-reading` 已提交 `ba25bf3` 并推送；版本号 `1.0.39+41`；PR 创建、CI 构建、合并 `main` 与 GitHub Release | 待执行，见「依赖与待确认事项」 |
| 本轮：语音服务与角色误抽修复（`feat/voice-services`） | 在线 Edge / OpenAI 兼容、离线 VITS 音色包、系统语音、静音四层候选链；语音服务面板与隐私同意；`cast_resolver.dart` 误抽防护（`a5134f7`） | 已提交并创建 PR（不合并），目标版本 `1.0.44+46`；本地验证通过：analyze 0 issue、全量测试 689 通过 / 0 失败、Windows debug 构建 33.4 s 与 exe 启动存活 18 s、Edge 真实合成 18288 B / 20448 B、离线真实推理 2.370 s / 2.056 s；真机/桌面实际播放、模型权重许可等仍待验证（见 §11） |

## 验收标准

可验证命令（在 `apps/reader` 目录，离线 `--no-pub`）：

```bash
flutter analyze --no-pub
flutter test --no-pub test/features/reader/speech_segmenter_test.dart test/features/reader/cast_resolver_test.dart test/features/reader/cast_store_test.dart test/features/reader/reader_settings_test.dart
flutter test --no-pub test/features/reader/speech_controller_test.dart test/features/reader/tts_engine_test.dart test/features/reader/flutter_tts_engine_test.dart
flutter test --no-pub test/features/reader/reader_speech_panel_test.dart test/features/reader/reader_chrome_layout_test.dart test/features/reader/settings_preferences_test.dart
```

清单（「据验证任务报告」指 2027-01-02 本地验证任务记录的离线结果；发版前复核（`pub get` / `analyze` / 多角色测试）结果见 PR 描述）：

- [x] 底座与设置：`speech_segmenter_test`、`cast_resolver_test`、`cast_store_test`、`reader_settings_test` 共 114 项全绿（据验证任务报告）。
- [x] 引擎与状态机：`tts_engine_test` + `speech_controller_test` 26 项全绿、`flutter_tts_engine_test` 28 项全绿；C1 复核 54/54（据验证任务报告）。
- [x] 设置页与阅读页：`settings_preferences_test` 77 项 + 回归 22 项通过；C1 合计 137 pass / 0 fail（`reader_speech_panel_test` 3/3、`reader_chrome_layout_test` 3/3、`settings_preferences_test` 19/19、`reader_settings_test` 58/58、引擎/控制器 54/54；据验证任务报告）。
- [x] 最近一次全包 `flutter analyze --no-pub`：No issues found（据 `reader-integration-recovery` 报告）。
- [ ] 真实语音验收：`flutter_tts` 真机/桌面实际发声、中文语音探测（`setLanguage('zh-CN')`/`'zh'`）、语速 0.5–2.0 与音高、试听、静音跟读降级在真实设备上的表现——**待验证**（当前仅单测 mock）。
- [ ] 各端构建与运行：Android / iOS / Windows / macOS / Linux（降级）/ 桌面右侧栏与手机底部弹层在真机或桌面端实跑——**待验证**（本轮未构建、未运行）。
- [x] 设计稿 18 项验收清单中依赖「正文当前句高亮、角色着色、小进度行朗读版、自动翻页」的项——**已实现**并随 `ba25bf3` 提交：当前句高亮与 `castTint` 正文着色（`_speechDecorations` / `_ReadingDecorations`）、`_speechProgressLabel` 小进度行朗读版、`_pageToSpeechSegment` / `_scrollSpeechSegmentIntoView` 自动翻页；离线测试见 `reader_speech_reading_test.dart` 等 11 个多角色测试文件。
- [ ] 设计稿 §8 八项待确认事项——**待用户确认**（面板默认状态、角色编辑弹层形态、停止后位置、试听示例句、角色色值、引擎不可用文案、设置页语速行高、名册上限提示）。
- [ ] 提交、推送、PR 与合并 `main`、CI 构建与 GitHub Release——**进行中**：功能提交 `ba25bf3` 已推送 `feat/multi-role-reading`，版本号已升为 `1.0.39+41`，发版提交与 PR 待 CI；不合并、不推 `main`、不 force。

**本轮（`feat/voice-services`，§11）追加验收标准**：见 §11「验收标准（离线命令）」与待验证/风险清单；在真实在线/离线语音与真机验证通过前，本轮整体保持「待验收」。

## 依赖与待确认事项

**外部依赖**：

- `flutter_tts ^4.2.5`（MIT，`apps/reader/pubspec.yaml:55`，`pubspec.lock:283-289`）；许可说明与传递依赖见 `THIRD_PARTY_NOTICES.md:106-119`。
- Android 11+ 包可见性：`apps/reader/android/app/src/main/AndroidManifest.xml:63-72` 已补 `TTS_SERVICE` `<queries>`（工作区改动）。
- 平台可用性：Android/iOS/macOS/Windows/Web 有插件实现，Linux 无实现 -> 运行时降级静音跟读；`SilentTtsEngine` 为兜底，不依赖任何平台通道。

**待确认（设计稿 §8）**：面板默认状态（点按钮才开 vs 记住上次）、角色编辑弹层形态（居中弹层 vs 面板内展开行）、停止后行为（回第 1 句 vs 停在当前句）、试听示例句文案、角色色值是否避开主题强调色、引擎不可用文案与是否加可关闭说明条、设置页语速行高度、角色名册/覆盖上限提示。

**发版现场（2027-01-02 发版准备时核对）**：

- 绑定功能分支 `feat/voice-services`（`git branch --show-current` 实测）；本轮功能提交基于 `origin/main` `fbcb268`（`Merge pull request #145 from Mr-cjf/docs/release-1.0.43-auto`，pubspec `1.0.43+45`，v1.0.43 已发布）；`git fetch` 时 `origin/main` 由 `dd3284a` 前进到 `fbcb268`，本分支已 rebase 到 `fbcb268`。
- 版本号升为 `1.0.44+46`（规则 X.Y.Z+B，按实际基线 `1.0.43+45` patch+1 / build+1）；发版提交随本次发布，推送 `feat/voice-services`；只创建 PR，不合并、不推 `main`、不 force。
- 历史绑定记录（2027-01-02 早先只读核对）：当时分支 `backup/pre-integration-20260102`、HEAD `d011410`、落后 `origin/main` 48 个提交（`origin/main` 当时为 `1b92065`、pubspec `1.0.36+37`），保留用于追溯。
- 发版剩余步骤（按 `AGENTS.md:130-185`）：① PR CI 通过；② 人工合并 `main`；③ 自动构建五端 release 与 GitHub Release；④ `docs-sync` 自动更新 `README.md` 与 `updates/*.json`；⑤ 复核各端验证状态——Android/iOS 真机与桌面实际播放通过前保持「待验证」。

## 关联文档

- 设计稿：[multi-role-reading/README.md](../../design/modu-ui-handoff/multi-role-reading/README.md)（功能说明、组件与实现映射、18 项验收清单、§8 待确认项、§9 文件与范围）、[multi-role-reading/index.html](../../design/modu-ui-handoff/multi-role-reading/index.html)（离线交互稿）。
- 源码（`apps/reader/lib/features/reader/`）：`speech/cast_models.dart`、`speech/speech_segmenter.dart`、`speech/cast_resolver.dart`、`speech/cast_store.dart`、`speech/tts_engine.dart`、`speech/flutter_tts_engine.dart`、`speech/speech_controller.dart`、`presentation/speech_panel.dart`、`presentation/reader_page.dart`、`presentation/settings_preferences_section.dart`、`data/reader_settings.dart`。
- 依赖与平台：`apps/reader/pubspec.yaml:55`、`apps/reader/pubspec.lock:283-289`、`THIRD_PARTY_NOTICES.md:106-119`、`apps/reader/android/app/src/main/AndroidManifest.xml:63-72`。
- 规范与索引：`docs/versions/README.md`（规范与需求索引）、`docs/platform-matrix.md`（平台状态）、`AGENTS.md:130-185`（试用版/正式版发布）、`AGENTS.md:197-202`（六端平台能力验收规则）。
- 测试文件（`apps/reader/test/features/reader/`）：`speech_segmenter_test.dart`、`cast_resolver_test.dart`、`cast_store_test.dart`、`speech_controller_test.dart`、`tts_engine_test.dart`、`flutter_tts_engine_test.dart`、`reader_speech_panel_test.dart`、`reader_chrome_layout_test.dart`、`settings_preferences_test.dart`、`reader_settings_test.dart`。
- 本轮语音服务（`feat/voice-services`）：见 §11「新增 / 修改文件清单」与「关联文档」；无独立设计稿/调研文档，依赖许可登记见 `THIRD_PARTY_NOTICES.md:209-215`。

## 变更记录

| 日期 | 来源或原因 | 原要求与新要求的差异 | 受影响范围 | 处理结果 |
| --- | --- | --- | --- | --- |
| 2027-01-02 | 发版前补齐文档（用户要求为多角色阅读补齐需求文档/索引/平台矩阵，并只读核对发版现场） | 首次建立需求文档，无既有差异 | 文档：本文件、`docs/versions/README.md` 索引、`docs/platform-matrix.md` | 新建本文件并登记索引与平台矩阵；未改代码、pubspec、设计稿或其他文档；未提交/推送/打 tag |
| 2027-01-02 | 发版准备（用户明确要求发版；发版任务执行） | 绑定分支由 `backup/pre-integration-20260102` 改为 `feat/multi-role-reading`；状态由「未提交、未发版」更新为「已提交 `ba25bf3`、发版准备中」；正文当前句高亮、角色着色消费、小进度行朗读版、自动翻页由「下一包待接入」更正为已实现 | 本文件、`docs/versions/README.md` 索引、`apps/reader/pubspec.yaml` `1.0.39+41` | 已同步文档、升版本号、提交推送并创建 PR（不合并，等 CI） |
| 2027-01-02 | 用户反馈静音跟读无声音、无语音服务 UI、角色误抽「黄结实的脖子」；用户要求 App 自带多音色语音服务，本轮在 PR #136 基础上实现 | 交付范围由「只用本机系统语音 + 静音降级、不引入云端 TTS」扩展为「Edge / OpenAI 兼容在线 + 离线 VITS 音色包 + 系统语音 + 静音」四层候选链，并新增语音服务面板与角色误抽防护；绑定分支由 `feat/multi-role-reading` 改为 `feat/voice-services`；状态记为「发版准备中 / 待验收」 | 本文件（元信息、§11、验收、阶段成果、变更记录）、`docs/versions/README.md` 索引行、`docs/platform-matrix.md` 多角色阅读/朗读验收节；源码在 `feat/voice-services` 工作区（未提交） | 已补充 §11 背景/交付范围/文件清单/验收命令/待验证与风险；仅改三份文档，未改代码、pubspec、THIRD_PARTY；未提交/推送；真实在线/离线语音与真机仍标「待验证」 |
| 2027-01-02 | 发版准备（用户已授权发版）；发版验证回执确认 analyze 0 issue、全量 689 通过 / 0 失败、Windows debug 构建与 exe 存活、Edge 真实合成、离线真实推理通过；`origin/main` 前进到 `fbcb268`（`1.0.43+45`，v1.0.43 已发布）；设计稿本轮已补语音服务 | 状态由「发版准备中 / 待验收（工作区未提交，1.0.42+44）」更新为「发版准备中 / 待合并（已提交并创建 PR，目标版本 `1.0.44+46`）」；Edge 令牌 403 风险改为已修复并写入真实合成数据；离线真实推理与 Windows 构建/启动/全量测试由待验证改为本地已验证；真机/真机播放仍标待验证；设计稿由「无独立设计稿」改为关联已补语音服务的交接稿 | 本文件（元信息、§11、验收清单、阶段成果、发版现场、变更记录）、`docs/versions/README.md` 索引行、`docs/platform-matrix.md` 多角色阅读/朗读验收节、`apps/reader/pubspec.yaml` `1.0.44+46` | 已同步文档、升版本号、提交推送并创建 PR（不合并，待下一包合并与监控 CI）；未改 readme/updates 等其他文档 |
