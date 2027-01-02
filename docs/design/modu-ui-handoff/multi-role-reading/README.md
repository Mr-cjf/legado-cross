# 映想 · 多角色阅读（多角色朗读）

**可交互设计稿 · MVP 范围**　[打开离线交互稿](./index.html)（单文件，无外网依赖，`file://` 直接打开）

> **实现授权说明**：用户已于本任务明确要求直接实现，本设计稿作为实现前交付物同步产出。本文档与 [index.html](./index.html) 只新增本目录文件，不改 `apps/reader/` 任何源码；实现团队按本稿落地 UI 后须回写 [visual-spec.md](../visual-spec.md) 并按本稿更新对应设计稿。
>
> 原型中的语音播放、试听音色、章节接管均为**状态演示**：不发出真实声音，也不访问网络。

打开后默认是**手机档（<600）**、纸白主题、朗读面板已打开、停在第 3/27 句（「张三 · “你来了。”」）。顶部工具栏可切换场景（阅读页 / 设置页）、三档宽度、四套阅读主题（纸白 / 羊皮纸 / 护眼 / 夜间）、以及空态与异常态（标准 / 无对白 / 未检测到角色 / 引擎不可用）。

## 1. 功能说明

在文字阅读中按句朗读整章，并区分旁白与小说角色的音色：

1. 阅读页**文本菜单**（目录 / 进度导航 / 样式设置所在行）新增第 3 个 `_ChromeButton`「多角色朗读」，点击打开**朗读面板**：手机与平板为底部弹层（最大宽 620、最大高 86%），桌面 ≥1200 为右侧栏（宽 316），结构参照现有样式面板（左侧 4px 强调色标记 + 标题 + 关闭按钮）。
2. 面板内容：
   - 播放控制：上一句、播放 / 暂停 / 继续、停止、下一句；右侧显示句进度「3/27」。
   - 朗读语速滑块 `0.5–2.0`（默认 `1.0`，步进 `0.05`，文案 `1.00×`）；「自动下一章」开关；引擎状态行（「系统语音 · 中文可用」或「静音跟读 · 本机无可用中文语音」）。
   - 「角色与音色」：旁白一行（固定音色，不可改）+ 检测到的角色列表；每行显示角色名、类型封签（男声 / 女声 / 童声 / 年长）、当前音色选单（旁白 / 男声 / 女声 / 童声 / 年长）、试听按钮、「更多」（重命名 / 别名 / 性别 / 类型）；分区右上角「＋ 添加角色」。
   - 当前句卡片：当前朗读句全文（最多 2 行截断）+ 「改派这句」下拉（旁白 + 角色列表）。
   - **角色着色**开关（默认关闭）：对白按角色色循环着色；只在开关开启时生效。
3. 朗读中**阅读页小进度行**（既有高 36px）：左侧章节名位置改为「角色名 · 当前句节选」（如「张三 · “你来了。”」）；右侧页码与全书百分比**保持原样不动**（稿中为「3/12 4.2%」）。
4. 正文**当前句高亮**：只改背景底色（`--hl`），不加内边距、边框、字重或字号，不改排版度量；分页测量与渲染共用同一排版不受影响。
5. 设置页「外观与阅读」分组新增「多角色阅读」子分区三项：**角色着色**、**朗读语速**、**自动朗读下一章**。与阅读页朗读面板共用同一份设置（当前稿中以脚本共享状态演示）。
6. 空态与异常态：本章无对白（仅旁白）；未检测到角色；引擎不可用降级静音跟读；角色编辑表单校验（空名、超长、重名、别名数量与长度）。

## 2. 设计依据

### 2.1 竞品与社区方案（仅设计参考，未复制任何代码或素材）

| 来源 | 借鉴点 | 本稿取舍 |
| --- | --- | --- |
| Readest · 多角色朗读 | 阅读页内一次性展开的朗读控制条，播放/暂停/停止与当前句同步高亮 | 采用「面板 + 正文当前句底色高亮」，但控制收进独立面板，避免挤压正文宽度；进度以句为单位 |
| ElevenReader · Character Voices | 每个角色绑定一个音色标签，当前句归属可视化、可一键切换说话人 | 采用「角色行：名字 + 音色封签 + 音色选单」，并补「改派这句」做单句人工纠偏；不引入云端音色库，只用本机系统语音的 5 类固定音色 |
| legado-with-MD3 PR #2371 | 朗读按句切分、上一句/下一句与语速控制；设置项与阅读页联动 | 采用 0.5–2.0 语速步进 0.05 与「自动下一章」开关；不照搬其播放器页面，直接复用现有阅读页文本菜单与样式面板形态 |

### 2.2 项目现有依据（本次实读）

| 依据 | 位置 | 被本稿取用的内容 |
| --- | --- | --- |
| 设计稿先行强制要求 | [AGENTS.md:24-33](../../../../AGENTS.md#L24-L33) | 先产出 `index.html` + `README.md` 再实现；只写设计稿目录 |
| 原型结构要求 | [AGENTS.md:204-249](../../../../AGENTS.md#L204-L249) | 本稿为独立目录单文件交互稿（不触碰 `prototype/` 多文件拆分体系）；CSP 约束的「离线零网络」原则在此体现为不引任何外网资源 |
| 四套阅读主题色 | [reader_settings.dart:66-116](../../../../apps/reader/lib/features/reader/data/reader_settings.dart#L66-L116) | `ReaderThemes.paper / sepia / green / night` 的 background / surface / text / secondaryText / accent / onAccent / divider |
| 阅读主题与动效常量 | [reader_theme.dart:81-104](../../../../apps/reader/lib/features/reader/presentation/reader_theme.dart#L81-L104)、[:577-593](../../../../apps/reader/lib/features/reader/presentation/reader_theme.dart#L577-L593) | 四纸色、`ReaderMotion.fast=180ms`、`medium=320ms`、`enter` 缓动；44px 触控、2px 焦点环（[reader_theme.dart:264-266](../../../../apps/reader/lib/features/reader/presentation/reader_theme.dart#L264-L266)） |
| 现有样式面板结构 | [reader_style_panel.dart:65-109](../../../../apps/reader/lib/features/reader/presentation/reader_style_panel.dart#L65-L109) | 面板头（4×18 强调色标记 + 17px 衬线标题 + 关闭按钮）、`_sectionLabel`（12px/1.4 字距）、`_SliderRow`、开关与选段的样式基准 |
| 文本菜单与小进度行 | [reader_page.dart:2980-3030](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2980-L3030)、[:2099-2179](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2099-L2179) | 文本菜单：目录 / 导航（Expanded）/ 样式设置，`_ChromeButton` 48px；小进度行 `_smallProgressHeight = 36.0`，左章节名 + 右页码与全书百分比 |
| 正文渲染 | [reader_page.dart:4362](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L4362) 起的 `_PageContent` | 当前句高亮必须不改排版度量：只加底色 |
| 设置页偏好行样式 | [settings_preferences_section.dart:167-228](../../../../apps/reader/lib/features/reader/presentation/settings_preferences_section.dart#L167-L228)、[:386-488](../../../../apps/reader/lib/features/reader/presentation/settings_preferences_section.dart#L386-L488) | `_PreferenceRow`：34px 圆形图标底 + 衬线 16px 标题 + 12px 说明 + 状态/开关/箭头；`_HintText`；「外观与阅读」现有两行（夜间模式 / 阅读样式）作为新分区的上下文 |
| 设置字段 | [reader_settings.dart:209-211](../../../../apps/reader/lib/features/reader/data/reader_settings.dart#L209-L211)、[:330-336](../../../../apps/reader/lib/features/reader/data/reader_settings.dart#L330-L336)、[:448-450](../../../../apps/reader/lib/features/reader/data/reader_settings.dart#L448-L450) | `castTint`（默认 false）、`speechRate`（默认 1.0）、`speechAutoNextChapter`（默认 true），已进入 `toJson`/`fromJson` |
| 朗读底座（已实现） | [speech/cast_models.dart](../../../../apps/reader/lib/features/reader/speech/cast_models.dart)、[speech/speech_segmenter.dart](../../../../apps/reader/lib/features/reader/speech/speech_segmenter.dart)、[speech/cast_resolver.dart](../../../../apps/reader/lib/features/reader/speech/cast_resolver.dart)、[speech/cast_store.dart](../../../../apps/reader/lib/features/reader/speech/cast_store.dart) | 5 类音色池 `kDefaultVoices`（旁白 / 男声 / 女声 / 童声 / 年长）；角色档案与别名；句切分（单句 >200 字二次切分、>400 字硬切）；对白归属置信度（0.3 未确定 / ≥0.8 命中 / 1.0 人工覆盖）；按书持久化 `reader.cast.v1.<bookId>` |

> 锚点行号以创作本稿时的源码为准，可能随实现漂移；以文件与符号名为准。

## 3. 色值与主题（跟随 `reader_theme` 调色板）

| 主题 | `ReaderThemeId` | 背景 | 浮层/面板底 | 正文 | 次要文字 | 强调色 | 强调底上文字 | 分割线 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 纸白 | `paper` | `#F6F1E6` | `#FCF8EF` | `#2C2721` | `#8A8071` | `#9C4A2F` | `#FFF7EC` | `#E3DBC9` |
| 羊皮纸 | `sepia` | `#EADCB9` | `#F2E7CC` | `#43331F` | `#846E4B` | `#8A5628` | `#FFF6E4` | `#D3C096` |
| 护眼 | `green` | `#CCE0C8` | `#D9E9D5` | `#22362A` | `#546C57` | `#2F6B4C` | `#F2FAF1` | `#B2CBB0` |
| 夜间 | `night` | `#101319` | `#1A1F28` | `#C9C3B7` | `#817D74` | `#D9A45B` | `#1B1408` | `#2A303B` |

- 以上 7 个颜色逐项取自 `ReaderThemes` 现有常量，**未新增主题色**；稿内 `--hl`（当前句高亮与强调底）与 `--wash`（悬停）由强调色加透明度派生，仅用于离线稿演示，落地时用 `palette.accent.withValues(alpha: …)` 对齐现有组件写法。
- **角色色**（仅「角色着色」开启时）：每个角色按角色列表顺序循环取四色。浅色主题一组（纸白/羊皮纸/护眼各微调），夜间提亮：纸白 `#8F4229 / #2F6B4C / #7A5A21 / #7B3F78`；夜间 `#E4A98A / #9FD0AC / #E0BC74 / #D8A8D0`。角色数超过 4 时循环。
- 设置页在真实应用取 `ModuPalette` 亮/暗语义色（`buildModuTheme`）；离线稿为便于对照，让设置页与阅读页共用同一组 `data-paper` 变量（纸白/羊皮纸/护眼为亮、夜间为暗）。
- 应用层底色用 `ReaderThemePalette.background / surface`；面板、卡片分别为 `surface` 与 `background`（与样式面板一致）。

## 4. 交互与状态说明

### 4.1 入口与面板形态

| 档位 | 判定 | 文本菜单 | 面板形态 | 遮罩 |
| --- | --- | --- | --- | --- |
| 手机 | 宽度 `<600` | 4 个按钮：目录 / 进度导航（‹ 3/12 ›）/ **多角色朗读** / 样式设置；高约 64，圆角 16，与正文列同宽（最大 620） | 底部弹层：`width = min(100%, 620)`、`max-height: 86%`、顶部圆角 20、内部滚动；顶部 38×4 拖拽把手 | `ReaderThemePalette.overlayScrim` 语义（稿中用半透明遮罩），点遮罩或 × 或 Esc 关闭 |
| 平板 | `600–1199` | 同上，正文列居中最大 640 | 同手机：底部弹层，居中，最大宽 620 | 同上 |
| 桌面 | `≥1200` | 同上 | 右侧栏：宽 **316**、全高、左侧 1px 分割线、无圆角与把手；打开时阅读页文本菜单与小进度行右边界让出 316（稿内 `.overlay-bottom{right:316px}`） | 无遮罩，不阻断阅读 |

- 面板打开：`ReaderMotion.medium`（320ms，`cubic-bezier(.38,0,.22,1)`，与现有样式面板及主题揭示同曲线）；底色与文字切换 180ms（`fast`）。
- 面板标题：左侧 4×18 强调色标记 + 衬线 17px「多角色朗读」；右侧 44×44 关闭按钮（底色 `background`，与样式面板一致）。
- 默认面板打开，便于审阅；关闭后可见完整阅读页与小进度行。

### 4.2 播放控制（`idle → playing ⇄ paused`，`stop` 回到 `idle`）

| 状态 | 主按钮图标与标签 | 说明 |
| --- | --- | --- |
| `idle`（就绪 / 已停止） | ▶「播放」 | 点停止：状态回 `idle`，句进度回到 `1/27`，阅读页高亮第 1 句 |
| `playing` | ❚❚「暂停」 | 主按钮 52×52 强调色底，带呼吸光环（减少动效时取消）；小进度行与高亮实时跟随 |
| `paused` | ▶「继续」 | 仅标签不同，从当前句继续 |
| 上一句 / 下一句 | ‹ / › | 首句时上一句禁用、末句时下一句禁用（透明度 0.36、不可聚焦点击）；切句后正文滚动到当前句附近 |

- 句进度文案保持「当前句/总句数」，例如 `3/27`，等宽数字。
- 停止不改变语速、音色、改派结果，只重置播放状态与句位置。
- **自动下一章**开：本章最后一句读完自动进入下一章第 1 句并继续朗读；关：停在末句，等待用户操作。原型不模拟章节切换。

### 4.3 语速、引擎与着色

- 语速滑块：`min=0.5 max=2 step=0.05`，默认 `1.0`；数值按两位小数显示（`1.00×`）；滑轨左侧已填充为强调色、右侧为分割线；读屏 `aria-valuetext="1.00 倍"`。面板与设置页两条滑块实时联动。
- 引擎状态行：默认「系统语音 · 中文可用」（绿点）；引擎不可用时切换为「静音跟读 · 本机无可用中文语音」（强调色点），并追加一行说明「引擎不可用，将静音跟读：只高亮当前句，不发声」。此时播放控制仍可用（高亮跟读），不弹阻断对话框。
- 角色着色：默认关闭；开启后正文对白按角色色着色（旁白保持正文色），当前句的高亮底色叠加；重命名角色不换色（按角色在列表中的序号取色）。
- 当前句高亮：`span.sent.current` 只设置 `background-color: var(--hl)`，无内边距/边框/字号变化，换行时 `box-decoration-break: clone` 保证断行处底色连续。

### 4.4 角色与音色

- 列表顺序：旁白（固定，音色选单禁用，仅可试听）→ 角色列表（按名册顺序）。
- 每个角色行：名字（衬线 15 粗）+ 封签（当前 `VoiceKind` 的中文名：男声 / 女声 / 童声 / 年长）；下方一行是音色选单（旁白、男声、女声、童声、年长，当前选中为 `voiceId`，缺省回退 `kind`）；行右侧 44×44 的「试听」和「更多」。
- 改音色：选单变化立即生效并持久化（`CharacterProfile.voiceId`）；旁白行不可改。
- 试听：按钮短暂高亮并弹出提示条「试听 · 张三（男声）· 原型演示不发声」；真实实现调用 TTS 朗读一小段示例句。
- 「更多」打开编辑弹层；「＋ 添加角色」打开同一弹层的新增模式。

### 4.5 当前句卡片与「改派这句」

- 显示当前句角色标签（旁白或其他角色名）与全文，**最多 2 行**（超出以省略号截断，完整句子仍在正文高亮处）。
- 「改派这句」下拉：旁白 + 全部角色；选中即写回当前句归属（`CastOverride`：章节 + 起止偏移 + FNV-1a 校验，置信度 1.0，正文变化后自动失效）；小进度行左侧、正文着色同步更新。
- 在「无对白」「未检测到角色」演示态下，改派下拉禁用且只显示旁白。

### 4.6 正文着色与小进度行

- 小进度行左侧：`角色名 · 当前句节选`（角色名加粗；节选超过 16 字以 `…` 截断；旁白句显示「旁白 · …」）；右侧保持 `3/12 4.2%` 不随朗读句变化。
- 只有朗读面板打开或朗读进行时小进度行才替换左侧内容？——设计口径：**面板打开或朗读状态非 `idle` 时显示「角色名 · 当前句节选」，否则显示原章节名**。离线稿为便于审阅，无论状态都显示朗读版小进度行。

### 4.7 空 / 异常态（原型工具栏「状态」可切换）

| 场景 | 触发 | 面板表现 | 其他位置 |
| --- | --- | --- | --- |
| 本章无对白 | 切片完成但 `isDialogue=false` 占多数 / 无对白块 | 「角色与音色」区只保留旁白行 + 提示「本章没有检测到对白，全部内容将按旁白朗读。」；不显示角色列表；「添加角色」仍可用 | 小进度行左「旁白 · 节选」；改派下拉仅旁白并禁用；正文不着色 |
| 未检测到角色 | 角色名册为空（少于 2 次出现且无明确归属） | 角色列表区显示提示「还没有识别到角色。点右上角「添加角色」手动补充，再用「改派这句」指定说话人。」；添加角色保存后恢复正常列表 | 对白按旁白朗读；改派下拉仅旁白并禁用 |
| 引擎不可用 | TTS 无可用中文语音 | 状态行「静音跟读 · 本机无可用中文语音」+ 警告说明；面板其余控件保持可操作 | 播放按钮进入静音跟读；正文高亮与小进度行照常跟随 |
| 加载/分析中 | 章节加载时先切片后归属（真实实现） | 面板显示骨架或上一章列表并禁用改派；不展示过期句（实现细节，本稿未绘骨架） | — |

### 4.8 角色编辑表单校验（「更多」/「＋ 添加角色」弹层）

字段：角色名（必填）、别名（多个用顿号或逗号分隔，最多 3 个）、性别（男 / 女 / 未指定）、类型（男声 / 女声 / 童声 / 年长）。校验错误显示在按钮上方（`role="alert"`），不关闭弹层、不丢输入：

| 规则 | 文案 |
| --- | --- |
| 角色名为空 | 角色名不能为空 |
| 角色名超过 12 个字 | 角色名最多 12 个字 |
| 与其他角色重名 | 已有同名角色，请换一个名字 |
| 别名超过 3 个 | 别名最多 3 个 |
| 单个别名超过 12 个字 | 单个别名最多 12 个字 |
| 别名与角色名相同 | 别名不能与角色名相同 |

- 保存：新增入册；编辑时若改名，所有以旧名归属的句子一起改名（`CastDocument.updateCharacter` 的语义）；改名不改变其已选音色。
- Esc 或「取消」关闭弹层；焦点先落在角色名输入框。
- 真实实现中角色上限 60（`CastDocument.maxCharacters`）、覆盖上限 200（`maxOverrides`），超出裁掉最旧记录——稿内不改名册上限。

## 5. 组件清单与实现映射

状态口径：**已有** = 本次读取时已在 `apps/reader` 中；**待/在实现** = 任务书指定的目标文件，写作本稿时尚未落地（路径按约定，最终以实现提交为准）。

| 组件 / 能力 | 稿中位置 | 实现映射 | 状态 |
| --- | --- | --- | --- |
| 音色池、角色档案、分段、覆盖、角色文档 | 音色选单 5 项；封签；改派；编辑弹层的性别/类型 | [speech/cast_models.dart](../../../../apps/reader/lib/features/reader/speech/cast_models.dart)：`VoiceKind`、`CastGender`、`VoiceProfile`、`kDefaultVoices`、`CharacterProfile`、`SpeechSegment`、`CastOverride`、`CastDocument`、`normalizeCastName` | 已有 |
| 章节正文切句（>200 字二次切分、>400 字硬切） | 句进度 27 句；当前句全文 | [speech/speech_segmenter.dart](../../../../apps/reader/lib/features/reader/speech/speech_segmenter.dart)：`SpeechSegmenter.segment` | 已有 |
| 对白说话人归属与角色名册推断 | 角色列表、封签、改派后的归属 | [speech/cast_resolver.dart](../../../../apps/reader/lib/features/reader/speech/cast_resolver.dart)：`CastResolver.analyze`（override 1.0 / 命中 ≥0.8 / 未确定 0.3） | 已有 |
| 角色文档持久化（按书） | 改音色、改派、编辑保存 | [speech/cast_store.dart](../../../../apps/reader/lib/features/reader/speech/cast_store.dart)：`CastStore.load/save`，键 `reader.cast.v1.<bookId>` | 已有 |
| 朗读状态机（idle/playing/paused、句游标、语速、停止、自动下一章） | 面板顶部控制、语速、自动下一章、小进度行、当前句 | `speech/speech_controller.dart`（`speech/` 下，待/在实现） | 待/在实现 |
| TTS 适配与引擎可用性（中文语音探测、降级静音跟读） | 引擎状态行与警告说明 | `speech/tts_engine.dart`（`speech/` 下，待/在实现） | 待/在实现 |
| 朗读面板 UI | 底部弹层 / 桌面右栏、角色列表、当前句卡片、角色编辑弹层 | `presentation/speech_panel.dart`（待/在实现） | 待/在实现 |
| 文本菜单第 3 个 `_ChromeButton`「多角色朗读」 | 文本菜单（目录 / 进度导航 / 多角色朗读 / 样式设置） | [reader_page.dart](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart)：`_buildTextDock` 内的 `_ChromeButton`（约 :2980-3030 的 `_buildTextDock` 现行实现；工具栏按钮 `active` 态用 `palette` 强调） | 待接入 |
| 小进度行朗读版左侧 | 「张三 · “你来了。”」/「3/12 4.2%」 | [reader_page.dart:2099-2179](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2099-L2179)：`_buildSmallProgress` / `_SmallProgressRow`（保持 36px 高；右页码不变） | 待接入 |
| 正文当前句高亮与角色着色 | `.sent.current` 底色；对白角色色 | [reader_page.dart:4362](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L4362) 起 `_PageContent`（只加底色/文字色，不改 `readerBodyTextStyle` 的度量字段） | 待接入 |
| 设置页「多角色阅读」三项 | 设置页场景 | [settings_preferences_section.dart](../../../../apps/reader/lib/features/reader/presentation/settings_preferences_section.dart)：`SettingsAppearanceSection` 内新增子分区（复用 `_PreferenceRow`、`_HintText`；开关与滑块沿用样式面板的 `SwitchTheme` / `SliderTheme` 取值） | 待接入 |
| 设置字段 | 角色着色 / 语速 / 自动下一章 | [reader_settings.dart](../../../../apps/reader/lib/features/reader/data/reader_settings.dart)：`castTint`（:209，默认 false）、`speechRate`（:210，默认 1.0）、`speechAutoNextChapter`（:211，默认 true），已参与 `copyWith`/`toJson`/`fromJson`/`==` | 已有 |

设计 token 与组件对应：`--bg`→`palette.background`，`--surface`→`palette.surface`，`--ink`→`palette.text`，`--muted`→`palette.secondaryText`，`--accent`→`palette.accent`，`--on-accent`→`palette.onAccent`，`--line`→`palette.divider`；触控最小 44×44（`kModuMinTapTarget`）；焦点环 2px 强调色、偏移 4（`kModuFocusWidth/Offset`，稿中为 2px outline 等价呈现）。

## 6. 无障碍与动效

- **触控**：所有可操作控件热区 ≥44×44（面板关闭按钮 44、播放主键 52、试听/更多 44、文本菜单按钮 44/48）；语速滑块轨道 3px，但输入热区 44 高。
- **键盘**：Tab 可遍历工具栏、面板按钮、选单、滑块与弹层；Enter/空格触发按钮，方向键调整滑块与选单；`Esc` 先关角色编辑弹层，再关朗读面板。
- **读屏**：图标按钮均有 `aria-label`/`title`；开关用原生 `checkbox` 带标签；滑块带 `aria-valuetext`；引擎状态行 `role="status"`；小进度行 `role="status"` 朗读「角色名 · 当前句」；表单错误 `role="alert"` 并为输入加 `aria-label`（真实实现配 `Semantics` 与 `liveRegion`）。
- **对比**：正文与底色、强调按钮文字均沿用 `ReaderThemes` 已有取值；浅色角色色在纸白 `#F6F1E6` 上按 WCAG 相对亮度公式估算约 6.3 / 5.6 / 5.6 / 6.6（`#8F4229 / #2F6B4C / #7A5A21 / #7B3F78`），达到 AA 小字 4.5:1；夜间亮色角色色在 `#101319` 上应同样达到 AA，最终对比度以 Flutter 主题实测为准。
- **减少动效**：`prefers-reduced-motion: reduce` 时关闭面板位移、按钮呼吸光环、高亮过渡与滚动动画，只做即时状态切换；真实实现对应 `MediaQuery.disableAnimations`/平台减少动效。

## 7. 验收清单

- [ ] 阅读页文本菜单出现第 3 个 `_ChromeButton`「多角色朗读」，点击打开/收起朗读面板；面板打开时按钮为激活态。
- [ ] 手机 `<600` 与平板 `600–1199`：面板为底部弹层，最大宽 620、最大高 86%，内容超出可滚动；遮罩可见，点遮罩/×/Esc 关闭。
- [ ] 桌面 `≥1200`：面板为右侧栏，宽 316、全高，无遮罩；打开时文本菜单与小进度行不被遮挡。
- [ ] 顶部控制：播放→暂停→继续的状态与图标/标签切换正确；停止回到 `idle` 且句进度回到 `1/27`；上一句/下一句在首末句禁用；进度「3/27」随当前句变化。
- [ ] 语速滑块 0.5–2.0、步进 0.05、默认 1.0，显示 `1.00×`；面板与设置页联动。
- [ ] 自动下一章（默认开）与角色着色（默认关）两处（面板、设置页）状态一致，重复进入后保持。
- [ ] 引擎状态行两种文案正确切换；引擎不可用时降级静音跟读并说明「只高亮当前句，不发声」。
- [ ] 角色与音色：旁白行固定不可改；角色行显示名字、类型封签、当前音色选单（5 项）、试听、更多；改音色后选择保留；试听给出可见反馈；「＋ 添加角色」可用。
- [ ] 编辑弹层：重命名、别名（顿号/逗号分隔，≤3 个）、性别、类型均可改；六条校验规则逐条触发并就地提示；保存后列表、当前句下拉与小进度行同步；改名同时更新归属句子。
- [ ] 当前句卡片显示全文（2 行截断）与角色标签；「改派这句」切换角色后小进度行左侧、正文着色与卡片标签同步；仅影响当前句。
- [ ] 小进度行保持 36px 高；左侧「角色名 · 当前句节选」；右侧页码与百分比不变。
- [ ] 正文当前句只出现底色高亮，分页与排版度量不变（与未朗读时同页行数、断行一致）。
- [ ] 角色着色开启后对白按角色色循环着色、旁白保持正文色；关闭后恢复；夜间主题角色色可读。
- [ ] 设置页「外观与阅读」新增「多角色阅读」子分区三项齐全，文案与控件类型与稿一致；现有两行不受影响。
- [ ] 三档宽度（<600 / 600–1199 / ≥1200）切换无横向溢出；四套阅读主题（纸白/羊皮纸/护眼/夜间）下文本与控件可读。
- [ ] 空态：本章无对白（仅旁白提示、无角色列表）；未检测到角色（空态提示 + 添加角色可用）；引擎不可用（静音跟读提示）。
- [ ] 离线稿 `index.html` 无任何外网请求（本次创作时静态检查：0 处外部 URL 引用；`<script>` 语法经 `node --check` 通过）。
- [ ] 所有触控热区 ≥44×44；键盘可达；焦点可见；Esc 逐层关闭；读屏标签存在；减少动效时不播放位移动画。

## 8. 待确认项

1. **面板默认状态**：实现时是「点按钮才打开」还是进入阅读页记忆上次面板状态？（稿中默认打开仅为审阅方便。）
2. **角色编辑弹层形态**：稿中为居中 340px 弹层（编辑弹层）；是否改为面板内展开行，以少一层浮层？（引入「浮层叠加」需按视觉规范 §17 处理焦点与 Esc 层级。）
3. **停顿时行为**：点停止是回到第 1 句（稿中）还是停在当前句并取消高亮？句进度是否清零？
4. **试听文案**：真实试听读哪一段示例句（建议按音色给固定中文短句），试听时是否临时压低正文朗读（若有）。
5. **角色色值**：稿中四色循环仅作提案；请确认是否需要避开主题强调色（`--accent`），以及超过 4 个角色时是否允许重复。
6. **语音引擎细节**：系统语音不可用（无中文引擎 / 权限拒绝 / 无网络）时的文案是否统一为「静音跟读 · 本机无可用中文语音」，以及是否需要在面板顶部加一条可关闭的说明条。
7. **设置页语速行高度**：稿中该项因带滑块比现有 `_PreferenceRow`（半径圆图标 + 标题 + 说明 + 值）高约 44px，需确认与现有行高 82/80 及分组密度的关系。
8. 角色名册上限 60、覆盖上限 200 沿用数据层常量，UI 是否需要在达到上限时提示。

## 9. 文件与范围

- 新增：`docs/design/modu-ui-handoff/multi-role-reading/index.html`（离线可交互稿，单文件，内联 CSS/JS/图标 sprite，无外网资源）。
- 新增：`docs/design/modu-ui-handoff/multi-role-reading/README.md`（本文档）。
- 未修改 `apps/reader/`、`docs/design/modu-ui-handoff/prototype/` 或任何其他文件。
- **未验证项**：未在 macOS/Linux/Android/iOS 真实浏览器或 Flutter 真机上运行验证；离线稿仅做了脚本语法静态检查（`node --check`）；对比度、`prefers-reduced-motion`、读屏与 200% 缩放待在浏览器与 Flutter 中实测。
