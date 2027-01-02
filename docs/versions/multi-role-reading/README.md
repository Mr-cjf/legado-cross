# multi-role-reading：多角色阅读（多角色朗读）

| 字段 | 内容 |
| --- | --- |
| 需求标识 | multi-role-reading |
| 需求名称 | 多角色阅读：章节正文按句切分，区分旁白与 5 类固定音色并逐句归属朗读；角色名册与逐句改派按书持久化；自动下一章；角色着色 / 朗读语速 / 自动朗读下一章三项设置 |
| 绑定功能分支 | `backup/pre-integration-20260102`（2027-01-02 实测 `git branch --show-current`；用户已明确要求直接实现/发版，见「依赖与待确认事项」） |
| 目标合并分支 | `main` |
| 需求状态 | 待验收（工作区实现与离线验证完成；真实语音、真机/桌面运行待验证；正文当前句高亮、角色着色消费与小进度行朗读版留待下一包；未提交、未发版） |
| 创建日期 | 2027-01-02 |
| 更新日期 | 2027-01-02 |

> 分支绑定核对（2027-01-02）：`git branch --show-current` 实测为 `backup/pre-integration-20260102`，HEAD `d011410`（`chore: snapshot local work before upstream integration`），落后 `origin/main` 48 个提交（`origin/main` = `1b92065`，pubspec `1.0.36+37`），本机 `apps/reader/pubspec.yaml` 仍为 `1.0.32+33`。该分支是备份/集成快照分支而非专门的功能分支；本阶段如实填写真实分支，后续切到功能分支或同步 `main` 后必须同步回填绑定。发版现场与版本建议见「依赖与待确认事项」。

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

- **纯 Dart 底座** `apps/reader/lib/features/reader/speech/`（7 个文件）：
  - 已在 HEAD `d011410` 跟踪：`cast_models.dart`、`speech_segmenter.dart`、`cast_resolver.dart`、`cast_store.dart`（及其单测 `speech_segmenter_test.dart`、`cast_resolver_test.dart`、`cast_store_test.dart`）。
  - 工作区未跟踪新增：`tts_engine.dart`、`flutter_tts_engine.dart`、`speech_controller.dart`（及单测 `tts_engine_test.dart`、`flutter_tts_engine_test.dart`、`speech_controller_test.dart`）。
- **设置**：`ReaderSettings` 新增 `castTint`（默认 `false`）、`speechRate`（默认 `1.0`，区间 `0.5–2.0`）、`speechAutoNextChapter`（默认 `true`），已在 HEAD；设置页「外观与阅读」分组新增「多角色阅读」分区（工作区改动 `settings_preferences_section.dart`，角色着色开关、朗读语速滑块、自动朗读下一章开关）。
- **阅读页接线**（工作区改动 `reader_page.dart`）：文本菜单第 3 个按钮「多角色朗读」（key `reader-speech-button`）、`SpeechPanel`（手机/平板底部弹层最大宽 620、最大高 86%；桌面 ≥1200 右侧栏宽 316）、装配 `CastStore` + `SpeechController(systemEngine: FlutterTtsEngine())`、自动下一章回调、生命周期暂停、退出/手动切章停止、角色名册预加载。
- **朗读面板**（工作区未跟踪 `presentation/speech_panel.dart`）：播放/暂停/继续/停止/上一句/下一句、句进度、语速滑块、自动下一章开关、引擎状态行、旁白行 + 角色列表（改音色 / 试听 / 编辑 / 添加）、当前句卡片与「改派这句」下拉、角色编辑弹层及校验。
- **依赖与平台配置**：`flutter_tts ^4.2.5`（MIT，已在 HEAD 的 `pubspec.yaml` / `pubspec.lock`）；`THIRD_PARTY_NOTICES.md` 登记；`AndroidManifest.xml` 补 `TTS_SERVICE` `<queries>`（工作区改动）。
- **设计稿**：`docs/design/modu-ui-handoff/multi-role-reading/index.html` + `README.md`（18 项验收清单、组件与实现映射、§8 待确认项；注明用户已授权直接实现）。
- **测试**：`apps/reader/test/features/reader/` 下 `speech_segmenter_test.dart`、`cast_resolver_test.dart`、`cast_store_test.dart`、`speech_controller_test.dart`、`tts_engine_test.dart`、`flutter_tts_engine_test.dart`、`reader_speech_panel_test.dart`、`reader_chrome_layout_test.dart`、`settings_preferences_test.dart`、`reader_settings_test.dart`。
- **文档**：本需求文档、`docs/versions/README.md` 索引登记、`docs/platform-matrix.md` 多角色阅读/朗读验收状态。

明确排除：

- 不引入云端 TTS、在线音色库、账号登录或网络请求；不做声纹识别或模型训练；**严禁以中性字（他/她等）做性别启发**（归属只看「X 说/道/问/答/喊…」等规则、角色名/别名与称呼词启发）。
- 不修改书源解析、下载、应用更新、内置 dsh、阅读分页引擎等既有能力；不抄 GPL 代码（legado-with-MD3 PR #2371 仅作设计参考）。
- Linux 无 `flutter_tts` 插件实现，不提供真实语音，运行时降级静音跟读，不视为缺陷。
- **正文当前句高亮、角色着色（`castTint`）的正文消费、小进度行朗读版、自动翻页属「下一包待接入」**（`reader_page.dart:1983-1990` 注释明确「当前句高亮与小进度行由下一包接入」「留给下一包接正文高亮、小进度行与自动翻页」）；`castTint` 目前只在 `reader_settings.dart` 与设置页存在，阅读页尚未消费。设计稿 18 项验收清单中依赖这些能力的项不在本轮完成范围。
- 本轮未做真机/桌面构建与实际语音验收；单测 mock 不等同真机验证。

## 功能与行为

> 行号均以 2027-01-02 工作区文件为准（`apps/reader/lib/features/reader/` 相对路径）；以文件与符号名为准。标注「HEAD」的已在 `d011410` 提交，其余为工作区改动/未跟踪新文件。

### 1. 模型与默认音色池（`speech/cast_models.dart`，HEAD）

- 音色种类 `VoiceKind`（`:7`）：`narrator` / `maleAdult` / `femaleAdult` / `child` / `elder`；角色性别 `CastGender`（`:10`，仅展示与手动编辑，不直接决定音色）。
- `VoiceProfile`（`:13`）：`id`、`label`、`pitch`（音高倍率）、`rateMul`（语速倍率）；默认音色池 `kDefaultVoices`（`:51-57`）5 档：旁白（pitch 1.0 / rateMul 1.0）、男声（0.88 / 1.0）、女声（1.12 / 1.0）、童声（1.30 / 1.05）、年长（0.78 / 0.92）；`voiceById` / `defaultVoiceFor`（`:60-68`）未知 id 回退旁白。
- `CharacterProfile`（`:119`）、`SpeechSegment`（`:249`）、`CastOverride`（`:359`）、`CastDocument`（`:442`）；上限 `maxCharacters = 60`（`:452`）、`maxOverrides = 200`（`:453`），超出裁掉最旧记录；`fnv1a32OfRange`（`:688`）为段落文本计算 FNV-1a 校验值。
- 文件不依赖 Flutter 与 IO，JSON 解析对损坏/类型不符数据保持容错，不抛异常（`:1-4`）。

### 2. 章节切句（`speech/speech_segmenter.dart`，HEAD）

- `SpeechSegmenter.segment`（`:39`）把章节 `normalizedContent` 切分为按 `start` 升序、不重叠的片段；`start`/`end` 为输入字符串的 **UTF-16 偏移**，区间 `[start, end)` 可直接用 `content.substring(start, end)` 还原（`:3-4`）。
- 规则（`:6-12`）：按 `\n` 分段（不覆盖换行符）；段内同段闭合的配对引号（「」、“”、『』、`"…"`、`'…'`）识别为对白块，未闭合开引号不算对白；对白与旁白块按句末标点（。！？；…!? 及连续标点与右引号）切句；单句超过 `longSentenceLimit = 200`（`:22`）在逗号/顿号/分号处二次切分，子句仍超过 `hardCutLimit = 400`（`:25`）时硬切。

### 3. 对白归属与角色名册（`speech/cast_resolver.dart`，HEAD）

- `CastResolver.analyze`（`:35-69`）：先 `SpeechSegmenter.segment` 切分 → 扫描「{2~6 汉字名} + 说话动词」（`说/道/问/答/喊…`）抽取候选角色（同章 ≥2 次或出现在「X说：」/引号后紧随等明确归属位置才入册，每章/合计上限 60）→ 已有角色的 kind/gender/voiceId 保留用户设定，只补新角色 → 对白段命中 override（章节 + 起止偏移 + FNV-1a hash 全等）优先，置信度 1.0（`:49-55`）；旁白段 `speakerId = null`、置信度 0（`:56-59`）；对白段在前 30 字符（`_preWindow = 30`，`:22`）内找最近的「角色名/别名 + 说话动词」（最长匹配）、后 12 字符（`_postWindow = 12`，`:23`）内找紧随的归属，或引号内「X说：……」；命中置信度 ≥0.8，未确定时 `speakerId = null`、置信度 0.3（`:29-34`、`:60-64`）。称呼词启发用于归属；**不做中性字性别启发**。
- `resolveVoice`（`:73-80`）：`null`/旁白 → narrator；角色 `voiceId` 非空 → 该音色，否则按 `kind` 取默认音色；未知 id 回退旁白。

### 4. 角色文档持久化（`speech/cast_store.dart`，HEAD）

- 以 `reader.cast.v1.<bookId>` 为键存 JSON；`load` 对缺失/损坏/类型不符的数据返回空文档或忽略坏项，不抛异常；`save` 写回最新角色名册与 override（含 `fnv1a32` 校验值），随阅读存储持久化。

### 5. 引擎抽象与系统语音适配（`speech/tts_engine.dart`、`speech/flutter_tts_engine.dart`，工作区未跟踪）

- `SpeechEngineKind`（`tts_engine.dart:10-16`）：`systemVoice` / `silentFollow`；`TtsEngine` 接口（`:19-38`）：`kind`、`isAvailable()`、`speak({text, pitch, rate, onDone})`、`stop()`、`dispose()`。
- `SilentTtsEngine`（`tts_engine.dart:42-60`）：不发声，按文本长度估算时长（每字符约 180ms / rate，夹在 350ms–12s），Timer 到点调用 `onDone`，用于无系统语音时仍能跟读高亮与自动翻页（`:40-49`）。
- `FlutterTtsEngine`（`flutter_tts_engine.dart:21-70`）：基于 `flutter_tts ^4.2.5`；中文语音探测：不调用部分平台未实现的 `isLanguageAvailable`，改用 `setLanguage('zh-CN')` / `setLanguage('zh')`（返回 1 为成功），都失败时用 `getLanguages` 是否含中文兜底（`:59-64`）；探测结果与并发探测共享/缓存（`:43-50`），默认整体超时 3 秒（`:24`）；任何异常/超时（含 `MissingPluginException`）返回 `false`（`:59`）。
- 语速映射 `mapSpeechRate = (rate * 0.5).clamp(0, 1)`（0.5–2.0 → 0.25–1.0）；音高由 `VoiceProfile.pitch` 传入；完成信号由平台 completion 回调驱动，不依赖 `speak()` 返回的 Future（各平台 stop 语义不一致）；每次 speak / stop / dispose 递增代际 token，旧句迟到回调被丢弃（`:3-12`、`:36-50`）；speak 两次尝试都失败时抛出 `StateError` 交 `SpeechController` 的 try/catch 复位状态机为 `idle` 并提示，其余平台异常吞掉，不把用户文本写入日志（`:9-11`）。

### 6. 朗读状态机（`speech/speech_controller.dart`，工作区未跟踪）

- `SpeechPlaybackState`（`:17`）：`idle` / `playing` / `paused` / `buffering`。构造参数（`:31-46`）：`castStore`、`bookId`、`resolver`、`systemEngine`、`fallbackEngine`（默认 `SilentTtsEngine`）、`initialRate`、`initialAutoNextChapter`；`engineKind` 默认按 `systemEngine?.kind ?? SpeechEngineKind.silentFollow`。
- 公开状态（`:83-108`）：`state`、`isPlaying`、`engineKind`、`statusMessage`、`cast`、`segments`、`chapterIndex`、`currentIndex`、`currentSegment`、`rate`、`autoNextChapter`、`hasContent`。
- 策略（`:21-29`）：`pause` 递增 generation 并停止引擎、保留 `currentIndex`；`resume` 从当前句开头重播；`setRate` 不打断当前句，新语速从下一句起生效；`overrideSpeaker` / `updateCast` 只更新数据不重播当前句（当前句用旧音色播完，新音色从下一句生效，被 next/previous/jump 重播时用新音色）；`previewVoice` 不改变 state/currentIndex，若当时正在播放，试听结束后重播当前句。
- 控制 API：`start`（`:131`）、`pause`（`:217`）、`resume`（`:227`）、`stop`（`:242`）、`nextSentence`（`:251`）、`previousSentence`（`:264`）、`jumpToSegment`（`:270`）、`setRate`（`:276`）、`setAutoNextChapter`（`:285`）、`overrideSpeaker`（`:298`）、`updateCast`（`:329`）、`previewVoice`（`:342`）；`voiceFor`（`:115`）、`rateForVoice`（`:124`）把当前语速与音色 `rateMul` 相乘并夹在 0.5..2.0。
- 回调：`onRequestChapter`（`:74`）本章读完且 `autoNextChapter` 为 true 时请求加载下一章（页面加载完成后调用 `start` 继续）；未注册时读完置 `idle`（`_finishChapter`，`:437`）；`onCurrentSegmentChanged`（`:77`）当前句变化时回调（start 定位、自动推进、next/previous/jump）。

### 7. 设置项与设置页（`data/reader_settings.dart` HEAD；`presentation/settings_preferences_section.dart` 工作区）

- `ReaderSettings` 三字段（`reader_settings.dart:209-211` 默认值，`:360` 字段，`:456` `copyWith`，`:487` `toJson`，`:583` `fromJson`，`:614` `==`）：`castTint`（默认 `false`）、`speechRate`（默认 `1.0`，`minSpeechRate = 0.5`、`maxSpeechRate = 2.0`，回读时 `isFinite` 校验并 clamp）、`speechAutoNextChapter`（默认 `true`）。
- 设置页「外观与阅读」分组新增「多角色阅读」分区（`settings_preferences_section.dart:274-307`）：角色着色开关（行/开关键 `castTintRowKey` / `castTintSwitchKey`，`:132-137`；状态文案「开启/关闭」）、朗读语速滑块行（`speechRateRowKey` / `speechRateSliderKey` / `speechRateValueKey`，`:138-146`；滑块实现 `:610-690`，区间 0.5–2.0、步进 0.05）、自动朗读下一章开关（行键定义同区，状态「开启/关闭」）。三项与阅读页朗读面板共用同一份设置，重复进入保持。

### 8. 阅读页接入（`presentation/reader_page.dart`，工作区改动）

- 文本菜单新增第 3 个 `_ChromeButton`「多角色朗读」：key `reader-speech-button`（`:3292-3302`），图标 `Icons.record_voice_over_rounded`、tooltip「多角色朗读」、48px；激活态 = 桌面侧栏打开（`_isDesktop && _speechSideOpen == true`）或正在播放。
- 面板形态（`:1902-1969`）：桌面宽度 ≥1200 为右侧栏（`_speechSideOpen`，宽 316，见 `:2202-2215`），其余为底部弹层（`showModalBottomSheet`，最大宽 620、最大高 86%，与样式面板一致）；桌面侧栏与弹层都承载 `SpeechPanel`（`:1949-1959`、`:1972-1981`）；焦点归还 `_restoreFocus`（`:1667-1680`、`:1891-1900`）。
- 装配（`:299-309`）：`CastStore(widget.controller.storage)` 与 `SpeechController(castStore: _castStore, bookId: ..., systemEngine: FlutterTtsEngine(), initialRate: _settings.speechRate, initialAutoNextChapter: _settings.speechAutoNextChapter)`，监听 `_onSpeechChanged`；设置变化同步 `_syncSpeechSettings`（`:1993-2000`，`setRate` / `setAutoNextChapter`）；角色名册预加载 `_ensureSpeechCastLoaded`（`:2052-2068`）。
- 播放起点与自动下一章：`_startSpeechFromCurrent`（`:2003-2023`）从当前章/当前阅读位置开始；`_onSpeechRequestChapter` / `_continueSpeechOnChapter`（`:2024-2047`）停止当前朗读、加载下一章（`forSpeech: true`）后 `start(chapterIndex: next, content: ...)`；切章时非朗读流程会先 `stop`（`:629-637`）；退出、销毁、切后台生命周期暂停（`:407`、`:466`、`:486-488`、`:508`、`:1371`）。
- 当前句回调已注册到 `_handleSpeechSegmentChanged`（`:309`、`:1989-1990`），但方法体为空；`_onSpeechChanged` 注释说明「当前句高亮与小进度行由下一包接入」（`:1983-1987`）。正文当前句高亮、角色着色正文、小进度行朗读版与自动翻页尚未接入。

### 9. 朗读面板（`presentation/speech_panel.dart`，工作区未跟踪）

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

## 阶段成果

| 阶段 | 内容 | 状态 |
| --- | --- | --- |
| 阶段一：数据底座 | `cast_models.dart`、`speech_segmenter.dart`、`cast_resolver.dart`、`cast_store.dart` 与 `reader_settings.dart` 三字段已在 HEAD `d011410` 提交；单测 `speech_segmenter_test` / `cast_resolver_test` / `cast_store_test` / `reader_settings_test` 共 114 项全绿（据实现验证报告） | 已落地（离线验证） |
| 阶段二：引擎与状态机 | `tts_engine.dart`、`flutter_tts_engine.dart`、`speech_controller.dart` 工作区未跟踪新增；`tts_engine_test` + `speech_controller_test` 26 项全绿；`flutter_tts_engine_test` 28 项全绿 | 已落地（离线验证，未提交） |
| 阶段三：设置页与阅读页接入 | `settings_preferences_section.dart` 新增「多角色阅读」分区；`reader_page.dart` 接入入口、面板、装配与生命周期；`reader_speech_panel_test` 3/3、`reader_chrome_layout_test` 3/3、`settings_preferences_test` 19/19、`reader_settings_test` 58/58、`speech_controller_test` + `tts_engine_test` + `flutter_tts_engine_test` 54/54，C1 合计 137 pass / 0 fail；设置页测试 77 项 + 回归 22 项通过；最近一次全包 `flutter analyze --no-pub`：No issues found | 已落地（离线验证，未提交） |
| 阶段四：文档 | 本需求文档、`docs/versions/README.md` 索引一行、`docs/platform-matrix.md` 多角色阅读/朗读验收一节 | 本次完成 |
| 下一包（未开始） | 正文当前句高亮、角色着色（`castTint`）消费、小进度行朗读版、自动翻页（`reader_page.dart:1983-1990`）；设计稿 §8 待确认项定案 | 待开发 |
| 发版（未开始） | 同步 `origin/main`、提交推送、更新版本号、CI 构建与 Release | 待执行，见「依赖与待确认事项」 |

## 验收标准

可验证命令（在 `apps/reader` 目录，离线 `--no-pub`）：

```bash
flutter analyze --no-pub
flutter test --no-pub test/features/reader/speech_segmenter_test.dart test/features/reader/cast_resolver_test.dart test/features/reader/cast_store_test.dart test/features/reader/reader_settings_test.dart
flutter test --no-pub test/features/reader/speech_controller_test.dart test/features/reader/tts_engine_test.dart test/features/reader/flutter_tts_engine_test.dart
flutter test --no-pub test/features/reader/reader_speech_panel_test.dart test/features/reader/reader_chrome_layout_test.dart test/features/reader/settings_preferences_test.dart
```

清单（「据验证任务报告」指 2027-01-02 本地验证任务记录的离线结果；本次文档任务未重新运行测试）：

- [x] 底座与设置：`speech_segmenter_test`、`cast_resolver_test`、`cast_store_test`、`reader_settings_test` 共 114 项全绿（据验证任务报告）。
- [x] 引擎与状态机：`tts_engine_test` + `speech_controller_test` 26 项全绿、`flutter_tts_engine_test` 28 项全绿；C1 复核 54/54（据验证任务报告）。
- [x] 设置页与阅读页：`settings_preferences_test` 77 项 + 回归 22 项通过；C1 合计 137 pass / 0 fail（`reader_speech_panel_test` 3/3、`reader_chrome_layout_test` 3/3、`settings_preferences_test` 19/19、`reader_settings_test` 58/58、引擎/控制器 54/54；据验证任务报告）。
- [x] 最近一次全包 `flutter analyze --no-pub`：No issues found（据 `reader-integration-recovery` 报告）。
- [ ] 真实语音验收：`flutter_tts` 真机/桌面实际发声、中文语音探测（`setLanguage('zh-CN')`/`'zh'`）、语速 0.5–2.0 与音高、试听、静音跟读降级在真实设备上的表现——**待验证**（当前仅单测 mock）。
- [ ] 各端构建与运行：Android / iOS / Windows / macOS / Linux（降级）/ 桌面右侧栏与手机底部弹层在真机或桌面端实跑——**待验证**（本轮未构建、未运行）。
- [ ] 设计稿 18 项验收清单中依赖「正文当前句高亮、角色着色、小进度行朗读版、自动翻页」的项——**未落地**，`reader_page.dart:1983-1990` 注释留待下一包。
- [ ] 设计稿 §8 八项待确认事项——**待用户确认**（面板默认状态、角色编辑弹层形态、停止后位置、试听示例句、角色色值、引擎不可用文案、设置页语速行高、名册上限提示）。
- [ ] 提交、合并 `main`、CI 构建、更新版本号与发版——**未做**（本轮只读核对，不提交/不推送/不打 tag；见下节）。

## 依赖与待确认事项

**外部依赖**：

- `flutter_tts ^4.2.5`（MIT，`apps/reader/pubspec.yaml:55`，`pubspec.lock:283-289`）；许可说明与传递依赖见 `THIRD_PARTY_NOTICES.md:106-119`。
- Android 11+ 包可见性：`apps/reader/android/app/src/main/AndroidManifest.xml:63-72` 已补 `TTS_SERVICE` `<queries>`（工作区改动）。
- 平台可用性：Android/iOS/macOS/Windows/Web 有插件实现，Linux 无实现 -> 运行时降级静音跟读；`SilentTtsEngine` 为兜底，不依赖任何平台通道。

**待确认（设计稿 §8）**：面板默认状态（点按钮才开 vs 记住上次）、角色编辑弹层形态（居中弹层 vs 面板内展开行）、停止后行为（回第 1 句 vs 停在当前句）、试听示例句文案、角色色值是否避开主题强调色、引擎不可用文案与是否加可关闭说明条、设置页语速行高度、角色名册/覆盖上限提示。

**待确认（分支绑定与发版现场，2027-01-02 只读核对）**：

- 当前分支 `backup/pre-integration-20260102`（非 `main`；`git branch --show-current` 实测）；HEAD `d011410`；`git rev-list --count HEAD..origin/main` = **48**（落后 `origin/main` = `1b92065`，`Merge pull request #118 from Mr-cjf/integrate/1.0.36`，其 `pubspec.yaml` 为 `1.0.36+37`）；本机 `apps/reader/pubspec.yaml` 为 `1.0.32+33`。
- 远端 tag（`git ls-remote --tags origin`，exit 0）：`v1.0.32` → `a883625`（本地 `git show v1.0.32:apps/reader/pubspec.yaml` = `1.0.32+33`）、`v1.0.33` → `fc9691f`（PR #104，`1.0.33+34`）、`v1.0.34` → `243f865`（PR #112，`1.0.34+35`）、`v1.0.35` → `9c0b2b9`（PR #116，`1.0.35+36`）、`v1.0.36` → `1b92065`（origin/main，`1.0.36+37`）。**「1.0.33+34」已被占用，不可作为下一个版本号**；同步 `origin/main` 后的**建议版本号为 `1.0.37+38`**（沿用既有 build = patch + 1 约定：1.0.35+36、1.0.36+37）。
- `gh auth status`：未登录（exit 1，「You are not logged into any GitHub hosts」）；`gh release view v1.0.32 --repo Mr-cjf/legado-cross` 不可用（exit 4，「please run `gh auth login` or populate GH_TOKEN」）。`git ls-remote` 网络正常。
- 发版前还缺的步骤（按 `AGENTS.md:130-185` 试用版/正式版发布流程）：① 先合并/同步 `origin/main`（本地落后 48 个提交，避免分叉后覆盖他人在途改动）；② 提交工作区多角色改动（当前 `speech_controller.dart`、`tts_engine.dart`、`flutter_tts_engine.dart`、`speech_panel.dart`、`reader_page.dart`、`settings_preferences_section.dart`、`AndroidManifest.xml`、`THIRD_PARTY_NOTICES.md` 及新增测试、设计稿、需求文档均未提交/未跟踪，另有其他代理在途改动）；③ 更新 `apps/reader/pubspec.yaml` 版本号（建议 `1.0.37+38`）；④ 在 `main` 触发 CI（五端 release 构建 + `analyze-test` + `SHA256SUMS.txt` 校验）；⑤ 人工或自动发布 GitHub Release（独占行版本标记、资产校验）；⑥ 同步 `updates/preview.json`、`README.md` 下载入口与相关文档；⑦ 复核各端验证状态标注（真实语音与真机运行通过前保持「待验证」）。
- 分支绑定按现状如实填写为 `backup/pre-integration-20260102`；若后续在 `main` 直接开发/发版，须同步回填「绑定功能分支」并保留本轮绑定记录用于追溯。

## 关联文档

- 设计稿：[multi-role-reading/README.md](../../design/modu-ui-handoff/multi-role-reading/README.md)（功能说明、组件与实现映射、18 项验收清单、§8 待确认项、§9 文件与范围）、[multi-role-reading/index.html](../../design/modu-ui-handoff/multi-role-reading/index.html)（离线交互稿）。
- 源码（`apps/reader/lib/features/reader/`）：`speech/cast_models.dart`、`speech/speech_segmenter.dart`、`speech/cast_resolver.dart`、`speech/cast_store.dart`、`speech/tts_engine.dart`、`speech/flutter_tts_engine.dart`、`speech/speech_controller.dart`、`presentation/speech_panel.dart`、`presentation/reader_page.dart`、`presentation/settings_preferences_section.dart`、`data/reader_settings.dart`。
- 依赖与平台：`apps/reader/pubspec.yaml:55`、`apps/reader/pubspec.lock:283-289`、`THIRD_PARTY_NOTICES.md:106-119`、`apps/reader/android/app/src/main/AndroidManifest.xml:63-72`。
- 规范与索引：`docs/versions/README.md`（规范与需求索引）、`docs/platform-matrix.md`（平台状态）、`AGENTS.md:130-185`（试用版/正式版发布）、`AGENTS.md:197-202`（六端平台能力验收规则）。
- 测试文件（`apps/reader/test/features/reader/`）：`speech_segmenter_test.dart`、`cast_resolver_test.dart`、`cast_store_test.dart`、`speech_controller_test.dart`、`tts_engine_test.dart`、`flutter_tts_engine_test.dart`、`reader_speech_panel_test.dart`、`reader_chrome_layout_test.dart`、`settings_preferences_test.dart`、`reader_settings_test.dart`。

## 变更记录

| 日期 | 来源或原因 | 原要求与新要求的差异 | 受影响范围 | 处理结果 |
| --- | --- | --- | --- | --- |
| 2027-01-02 | 发版前补齐文档（用户要求为多角色阅读补齐需求文档/索引/平台矩阵，并只读核对发版现场） | 首次建立需求文档，无既有差异 | 文档：本文件、`docs/versions/README.md` 索引、`docs/platform-matrix.md` | 新建本文件并登记索引与平台矩阵；未改代码、pubspec、设计稿或其他文档；未提交/推送/打 tag |
