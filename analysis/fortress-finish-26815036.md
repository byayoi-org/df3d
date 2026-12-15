# 实时要塞的五项渲染改进与验收

2026-12-15 · df3d · Godot 4.8 stable · [原始调查](space-engineers-26815036.md) · [测量数据与源码 SHA-256](fortress-finish-26815036.json)

五项改动已进入实时要塞默认渲染路径。重新打开查看器即可使用，无需重做资源缓存。保留 GL 默认入口、Forward+ 高画质档、原有角色外观和每格 8 × 8 × 8 的天然地形密度。原世界预览仍由 `scripts/world.gd` 独立驱动。

## 如何对照

在同一机位依次使用下表的快捷键。每次切换时左上角会提示状态。F2 会让已加载区块陆续重建，需等墙梯刷新完成再比较。参数写在启动命令的 `--` 后面，例如 `.\run.cmd --rendering-method forward_plus -- --classic`。单独使用 `.\run.cmd` 即为 GL 新默认。

| 按键 | 默认开启的效果 | 关闭该项的启动参数 |
| --- | --- | --- |
| F2 | 石材调色、石料主体遮罩与墙梯统一增益 | `--legacy-materials` |
| F3 | 外露边的近景倒角 | `--no-bevels` |
| F4 | 按连通性取光、局部反射与进入观光时的照明策略 | `--legacy-lighting` |
| F5 | 多尺度投影、石面颗粒、积尘与湿润变化 | `--single-scale` |
| F6 | 人物场景受光，关闭后使用原三渲二 | `--toon` |

`--classic` 一次关闭五项，适合同版本对照。两种设置共用当前的区块管理、门楣封口与数据解析修复。旧版调查原图仍在 `.local/se-audit/`。本次全部输出另存于 `.local/finish-check/`。

- 自由镜头保留剖面补光。按 **V** 进入观光，默认采用真实场景光，约 0.45 秒收低均匀底光。再按 V 或 Esc 会恢复原机位和照明选择。
- **L** 单独开关室内查看灯，`--view-light` 可让它在启动时待命。无灯密室可以全黑。HUD 显示场景光或剖面辅助光，并区分查看灯已开、已关和待命。**I** 切换沉浸与剖面补光，同时重置查看灯选择。
- 默认曝光为 0.93。Forward+ 可选 `--auto-exposure`，两种渲染器都可选 `--far-reflections`。默认对照和 4K 测试均关闭这两个扩展。

## 同机位回放

本次使用本机录制 `.local/engraving-live.bin`。回放头包包含原进程号，脚本禁止查看器轮询，直接送入已录制的数据包。未接入正在运行的游戏，未更改游戏、存档或导入资源。使用本项目已有笔刷、贴图和自行生成的几何。记录中 1,299 个建造格有 1,208 个使用黏土岩，楼梯周围选取的 179 格全部为黏土岩。此比例只适用于这份录制。回放保留原有的 `hive` 和 `chain` 建筑未映射警告。

| Forward+，关闭五项 | Forward+，当前默认 |
| --- | --- |
| [![楼梯对照](../.local/finish-check/forward_plus-steps.png)](../.local/finish-check/forward_plus-steps.png) | [![楼梯默认](../.local/finish-check/forward_plus-steps-finish.png)](../.local/finish-check/forward_plus-steps-finish.png) |
| [GL 楼梯对照](../.local/finish-check/gl_compatibility-steps.png) | [GL 楼梯默认](../.local/finish-check/gl_compatibility-steps-finish.png) |

[回放脚本](se_compare.gd) 校验录制哈希，固定发布 320 个区块，冻结植被风相位。晴天 13 时，纵向视野 66°，1280 × 720，预热 112 帧，每个机位再渲染 32 帧。Y′ 为 8 位成图按 0.2126、0.7152、0.0722 加权的显示亮度，不能换算成照度。下面的 S 是侧墙测量框内逐像素 HSV 饱和度的均值。两套渲染器分别比较，不跨渲染器作线性光强比较。

### 1　石材与墙梯亮度

[材料表](../scripts/materials.gd) 增加黏土岩专色 `#998273`，这是按本次回放选用的灰褐色，未经实物测色。只对没有专色的母岩设饱和度上限，普通石材 0.24、层理岩 0.32、花岗岩类 0.26、黑曜石和大理石类 0.16。保留已有矿石、铜、木材等色板和旧录制的无编号回退。切换时原始材料记录、GPU 色表和 CPU 反弹光反照率同步更新。

[着色器](../shaders/df_material.gdshaderinc) 从原始 AO、法线起伏、明度和色差估计石材主体，减少砂浆、孔隙、夹杂的染色。素材没有逐像素的砂浆标签，遮罩是近似值。完整覆盖的干燥普通石材保留 0.81 倍的粗糙度起伏，原为 0.31。11 号顶面粗糙度 P5–P95 的公式推算从 0.803–0.849 扩至 0.822–0.943，12 号侧面从 0.814–0.841 扩至 0.851–0.920。实际还受混合、雕刻、天气和 mip 影响。已取消校准路径中雕刻底色的固定太阳方向明暗。

[墙体和楼板](../scripts/terrain.gd)、[直梯、残梯、折返梯和平台](../scripts/stairs.gd) 的人工增益统一为 1.0，选中反馈仍由地格标记和界面承担。表中每行累加上一行的设置，最后一行同时开启其余效果。

| 设置 | GL 侧墙 S | GL 楼梯 Y′ | Forward+ 侧墙 S | Forward+ 楼梯 Y′ |
| --- | ---: | ---: | ---: | ---: |
| 关闭五项 | 0.7812 | 125.01 | 0.7744 | 89.43 |
| [换色及主体遮罩，保留原增益](../.local/finish-check/forward_plus-steps-palette.png) | 0.2143 | 149.68 | 0.2362 | 99.40 |
| [统一增益](../.local/finish-check/forward_plus-steps-gain.png) | 0.2199 | 111.86 | 0.2358 | 83.75 |
| [加外露倒角](../.local/finish-check/forward_plus-steps-edges.png) | 0.2199 | 117.75 | 0.2359 | 87.26 |
| 当前默认 | 0.2334 | 117.43 | 0.2466 | 86.77 |

### 2　外露边、门框和楼梯

[几何生成](../scripts/bevels.gd) 用平面切削得到单段倒角，按形状、四向边与竖角掩码、实际尺寸缓存网格。墙顶和楼板取 0.022 格，踏步前缘取 0.014 格，极薄的残梯按可用厚度收窄。相接平面不削边，覆盖墙顶的楼板负责外沿。剖面切口另设标志，保留平整切面。仅对角接触的墙保留交点，避免低机位看到亮缝。门洞在有顶时补齐门楣，门框内角随门向旋转。

[实例批次](../scripts/batch.gd) 远处保留原 MultiMesh。近处分组复用，本次楼梯机位两套后端各缓存 25 种变体。按实际渲染高度、投影和实例缩放计算宽度，0.55–1.05 像素间连续收回到原角。阴影和主视图共用收回位置。碰撞、拾取仍使用原有数据。

低角度侧光原图可按 [1 格](../.local/finish-check/forward_plus-grazing-1.png)、[4 格](../.local/finish-check/forward_plus-grazing-4.png)、[12 格](../.local/finish-check/forward_plus-grazing-12.png) 查看。另有[直梯上方](../.local/finish-check/forward_plus-stairs-upper.png)、[直梯下方](../.local/finish-check/forward_plus-stairs-lower.png)、[折返梯上方](../.local/finish-check/forward_plus-switchback-upper.png)和[折返梯下方](../.local/finish-check/forward_plus-switchback-lower.png)。

### 3　室内光、开口与探针连续性

[传播计算](../scripts/probes.gd) 保留 64 × 64 × 3 的局部网格与八轮反弹。增加一张 RGBA8 纹理，R 通道编码有效位与六向通路，GBA 保存入射方向的一阶矩。[表面取样](../shaders/surface.gdshaderinc) 对同层四个中心取样，按两侧通路剔除遮挡并归一化。对角点需要两条路径均畅通。上下层混合也要求双向接通。天气仍取当前位置的天空可见度。斜坡、石块和有方向的窗框使用项目原有密度数据判定开口。门扇因观光靠近而淡出时，关闭状态仍有独立的投影遮挡。打开活板门也不会删除真实楼板的遮挡。

回放中大厅机位选中的真实场景灯为 **0**。下表前三行使用录制本身，最后两行才加入三盏固定的测试灯。测试灯只存在于离线脚本，不写入游戏或产品默认场景。直射和反弹共享光源位置、色温、范围与功率参数，衰减模型各自计算。

| 大厅地板测量框 | GL Y′ | Forward+ Y′ |
| --- | ---: | ---: |
| [自由镜头辅助光](../.local/finish-check/forward_plus-hall.png) | 87.14 | 80.78 |
| [沉浸，无场景灯](../.local/finish-check/forward_plus-hall-immersive.png) | 0.00 | 0.00 |
| [沉浸，显式开启 L](../.local/finish-check/forward_plus-hall-view-light.png) | 27.91 | 54.62 |
| [三盏定点测试灯，原人物着色](../.local/finish-check/forward_plus-hall-smooth.png) | 65.48 | 51.80 |
| [相同灯位，场景受光人物](../.local/finish-check/forward_plus-hall-shaded.png) | 65.48 | 51.79 |

下表固定灯位、石材、阴影和人物着色，只切换探针的单点与连通插值。用原调查相同的地板矩形和反投影计算 1,235 对预计跨格的相邻像素，忽略地面凹凸与时间抖动。两套后端的跨格差分别下降 51% 和 38%，格内绝对差的变化均低于 0.03 级。

| 平均相邻像素亮度差 | 单点跨格 | 插值跨格 | 单点格内 | 插值格内 |
| --- | ---: | ---: | ---: | ---: |
| GL [单点](../.local/finish-check/gl_compatibility-hall-nearest.png) · [插值](../.local/finish-check/gl_compatibility-hall-smooth.png) | 12.223 | 5.939 | 5.687 | 5.704 |
| Forward+ [单点](../.local/finish-check/forward_plus-hall-nearest.png) · [插值](../.local/finish-check/forward_plus-hall-smooth.png) | 5.419 | 3.369 | 3.317 | 3.290 |

[合成房间](se_rooms.gd) 补足录制中没有的可控条件。每种设置 15 个机位。门外点灯，保持镜头不动，开门、再关，随后移去灯和屋顶。数值取画面中央 680 × 440 区域每四个像素抽样。关门和再关门时，室内采样点的探针红通道均为 0，开门升至 16，拆顶后天空可见度从 0 升至 255。

| 设置 | [关门](../.local/finish-check/forward_plus-closed.png) | [开门](../.local/finish-check/forward_plus-open.png) | [再关](../.local/finish-check/forward_plus-resealed.png) | [拆顶](../.local/finish-check/forward_plus-unroofed.png) |
| --- | ---: | ---: | ---: | ---: |
| GL | 0.234 | 26.086 | 0.234 | 185.432 |
| Forward+ | 0.701 | 27.142 | 0.701 | 166.324 |
| GL 远景反射 | 0.234 | 26.086 | 0.234 | 185.620 |
| Forward+ 自动曝光与远景反射 | 0.922 | 30.486 | 0.922 | 127.022 |

绕柱取[东](../.local/finish-check/forward_plus-column-0.png)、[北](../.local/finish-check/forward_plus-column-1.png)、[西](../.local/finish-check/forward_plus-column-2.png)、[南](../.local/finish-check/forward_plus-column-3.png)四个位点，逐点断言场景灯仍在同一世界坐标。上下楼时校验实际照明楼层和反射探针锚点。关门、开门、重封和拆顶的断言在四组设置中均通过。

### 4　表面层次与横移

[体素表面](../shaders/voxel.gdshader) 固定建筑砖缝的世界坐标，在石料主体叠加约 6–12 格的风化和近景颗粒。凹部、墙脚与雨水暴露共同影响积尘和湿润，颜色、法线和粗糙度沿用同一处的纹理定位。天然地形在斜向侧面混合两个投影，按像素覆盖范围向 0.237 倍的远景频率过渡。底色、法线、粗糙度、AO 共用显式梯度。近景颗粒在每像素约 0.004–0.030 格间淡出，远处不再加读该组纹理。

[横移测试](se_motion.gd) 使用同一石灰岩编号，左半为实例楼板，右半为连续密度场。俯视高度 2、26、64 格，每帧平移一个投影像素。以第 0 帧为基准，比较第 5、10、15 帧。每格数值依次为按世界位置对齐后的平均绝对 Y′ 差和不对齐的差。后者用于排除整片无纹理或纹理固定在屏幕上的假阳性。

| 距离 | GL 楼板 | GL 天然岩面 | Forward+ 楼板 | Forward+ 天然岩面 |
| --- | ---: | ---: | ---: | ---: |
| [2 格](../.local/finish-check/forward_plus-pan-2-0.png) | 0.004 / 9.46 | 0.155 / 28.63 | 0.205 / 12.73 | 0.456 / 30.21 |
| [26 格](../.local/finish-check/forward_plus-pan-26-0.png) | 0.005 / 2.25 | 0.005 / 11.05 | 0.132 / 3.94 | 0.472 / 15.95 |
| [64 格](../.local/finish-check/forward_plus-pan-64-0.png) | 0.007 / 2.12 | 0.002 / 10.43 | 0.080 / 3.46 | 0.270 / 14.79 |

这组平面横移排查贴图滑动和远处闪动。斜视和复杂遮挡还可查看[室外场景](../.local/finish-check/forward_plus-field.png)以及上面的侧光图。砖缝保留原有砌法，近看仍有规律的重复。

### 5　人物、反射与眼适应

[面部绘制和服饰图案](../shaders/resident_art.gdshaderinc) 由两条人物路径共享。[默认着色](../shaders/resident_trim.gdshader) 使用场景实际光照和 Schlick GGX，头发、皮肤、织物、丝绸、皮革和金属分别设置反射响应。铁甲金属度为 0.91，粗糙度基准为 0.31，穿戴品质和磨损继续参与。保留原网格、发型、比例和脸部图案。F6 可切回[三渲二](../shaders/resident_toon.gdshader)。

同一人物的[日照](../.local/finish-check/forward_plus-resident-sun.png)、[转镜头](../.local/finish-check/forward_plus-resident-turn.png)、[有顶侧光](../.local/finish-check/forward_plus-resident-shade.png)可检查脸部图案和甲片反射。另用同一实例平移穿过门洞，保持镜头与人物相对位置不变。取脸和躯干共同覆盖的固定矩形，画面从[门外](../.local/finish-check/forward_plus-crossing-0.png)经过[门槛](../.local/finish-check/forward_plus-crossing-40.png)进入[室内](../.local/finish-check/forward_plus-crossing-80.png)。每 20 帧均值在 GL 下为 93.77、91.37、57.34、65.43、81.09，在 Forward+ 下为 96.30、92.66、66.84、57.31、67.42。此项只测光照过渡，没有新增行走动画。

[环境反射](../scripts/lighting.gd) 使用世界坐标锚点。遮挡分区、室内外和楼层变化触发重新定位。室内使用 10 × 2.4 × 10 的盒投影，室外使用 16 格立方体，普通脏更新分别间隔至少 12 和 24 帧。密闭无光区抑制天空反射回退。可选 56 格远景反射只在室外显示。Forward+ 可选眼适应只在实时要塞使用本次调校的 28–72 灵敏度范围和 0.042 比例，原世界沿用既有设置。

## 4K 连续移动

[基准脚本](se_bench.py) 在 NVIDIA GeForce RTX 5090 上逐进程运行。3840 × 2160、渲染比例 1.0，关闭垂直同步和帧率上限。两个后端各跑四组，每组把关闭五项与当前默认各跑一次，下一组反转次序。每个进程先预热 112 帧，再移动预热 64 帧，连续记录 240 帧。每种设置 960 帧，总计 3,840 帧。表中分位数合并同一设置的四轮原始样本，耗时单位为毫秒。

| 后端 | 设置 | 整帧 P50 / P95 / P99 | 视口 GPU P50 / P95 | 绘制调用 P50 / P95 | 四轮 GPU 中位数 |
| --- | --- | ---: | ---: | ---: | --- |
| GL | 关闭五项 | 14.75 / 37.37 / 60.73 | 14.358 / 15.965 | 1051.5 / 1221.05 | 14.56、14.40、14.09、14.28 |
| GL | 当前默认 | 15.00 / 32.80 / 59.21 | 14.528 / 15.853 | 1116.0 / 1301.0 | 14.50、14.69、14.44、14.54 |
| Forward+ | 关闭五项 | 30.45 / 53.53 / 87.47 | 25.118 / 33.087 | 1039.0 / 1190.05 | 22.75、28.97、22.88、28.85 |
| Forward+ | 当前默认 | 31.59 / 54.07 / 75.26 | 30.525 / 34.271 | 1104.0 / 1270.0 | 31.04、30.45、28.22、30.81 |

GL 的整帧中位数增加 0.26 ms，绘制调用中位数增加 64.5 次。Forward+ 的整帧中位数增加 1.15 ms，绘制调用中位数增加 65.0 次。两套渲染器均有长帧，未达到稳定的 4K 60 帧。原调查没有指定硬性帧时预算。首批两轮的 GL 对照 GPU 中位数曾分别为 4.57 和 19.95 ms，波动较大，因此另用完整四轮交替测试作为表中结果。单次计时无法分离系统负载、驱动调度和各个开关的独立成本。

运动路径在楼梯附近连续改变三轴位置、俯仰和偏航，垂直方向跨过照明楼层。每帧更新镜头、角色和探针传播，每 12 帧重选场景灯，其余帧跟踪查看灯。整帧耗时取相邻两次 `frame_post_draw` 信号之间的实际时间。视口 GPU 计时和全帧绘制调用来自 Godot，绘制调用包含阴影等额外通道，分位数可为小数。详细数据还列出视口 CPU 时间和图元数。测试固定已加载区块，未包含实时采集、全地图流送或首次生成工作，不能据此保证其他存档和硬件的帧率。

## 回归范围和复现

[新增回归](../tests/finish.gd) 共 2,857 项检查，失败 0。覆盖材料家族、旧版地格、色表与反弹同步、按键切换、几何闭合与朝向、九级踏步尺寸、跨区块楼板、斜角墙缝、剖面、拾取、远近替换、门、窗、斜坡、楼板、活板门以及进入和退出观光时的状态恢复。

- 既有 19 组 Godot 测试全部通过。照明还在 GL 和 Forward+ 各跑了一次窗口渲染。独立探针审计检查 9 个发光点、4 / 8 盏投影灯预算以及遮挡与窗向。
- 41 项 Python 测试全部通过，包含本机安装数据和资源缓存核对。未配置 `ENSHROUDED_DIR` 时会跳过其中两项。
- 原世界在两套后端均通过 `tests/optics.gd`。单独捕获[基础色](../.local/preview/finish-forward_plus-1.png)、[法线](../.local/preview/finish-forward_plus-4.png)、[粗糙度](../.local/preview/finish-forward_plus-5.png)和[天空可见度](../.local/preview/finish-forward_plus-10.png)，共 8 张 3840 × 2160 调试图。原世界数据单列，未套用要塞的材料和光照测量框。
- 本机 PNG、录制、帧级原始数据、资源包和日志位于被忽略的 `.local/` 下。项目内的 [JSON](fortress-finish-26815036.json) 存放测量框、材料统计、源码哈希、光照与横移指标、帧时分位数、绘制调用及原世界调试图检查结果。图片链接需要在生成了相应文件的本机查看。

### PowerShell 复测步骤

在项目根目录执行，需要已准备好的本机资源、体素工作进程、原世界预览缓存、匹配哈希的录制，以及安装了 NumPy 和 Pillow 的 Python。渲染测试需要可用的 GPU。楼层测试使用实时帧时，让异步工作进程有时间回传。下面的命令会更新本地测试输出，不替换随文保存的报告。

```powershell
$godot = 'D:\godot\Godot_v4.8-stable_win64_console.exe'
$python = "$env:USERPROFILE\.cache\codex-runtimes\codex-primary-runtime\dependencies\python\python.exe"
$env:ENSHROUDED_DIR = 'D:\program\steam\steamapps\common\Enshrouded'
$cases = 'finish','materials','voxels','lighting','sections','residents','camera','engravings',
         'stones','trees','animals','buildings','item_stacks','statues','unexplored',
         'vegetation','water','environment','import'
foreach ($case in $cases) {
    & $godot --headless --script "tests/$case.gd"
    if ($LASTEXITCODE) { throw $case }
}
& $godot --headless --fixed-fps 60 --script tests/tour.gd
if ($LASTEXITCODE) { throw 'tour' }
& $godot --headless --script analysis/probe_audit.gd
if ($LASTEXITCODE) { throw 'probe_audit' }
& $python -m unittest discover -s tests -p 'test_*.py' -v
if ($LASTEXITCODE) { throw 'Python tests' }

foreach ($renderer in 'gl_compatibility','forward_plus') {
    $gpu = @('--windowed','--resolution','1280x720','--fixed-fps','60',
             '--audio-driver','Dummy','--rendering-method',$renderer)
    foreach ($scene in 'analysis/se_compare.gd','analysis/se_rooms.gd','analysis/se_motion.gd',
                       'tests/lighting.gd','tests/optics.gd') {
        & $godot @gpu --script $scene
        if ($LASTEXITCODE) { throw "$renderer $scene" }
    }
    $options = @('--','--far-reflections')
    if ($renderer -eq 'forward_plus') { $options += '--auto-exposure' }
    & $godot @gpu --script analysis/se_rooms.gd @options
    if ($LASTEXITCODE) { throw "$renderer optional" }
    foreach ($view in 1,4,5,10) {
        & $godot @gpu --script scripts/world.gd -- --capture "--view=$view" "--name=finish-$renderer-$view"
        if ($LASTEXITCODE) { throw "$renderer view $view" }
    }
}
& $python analysis/se_bench.py --godot $godot --rounds 4
if ($LASTEXITCODE) { throw '4K' }
& $python analysis/se_metrics.py --full --world > .local/finish-check/measurements.json
if ($LASTEXITCODE) { throw 'Measurement validation' }
```

只复查回放的室外和大厅时，分别运行两个渲染器的 `analysis/se_compare.gd`，然后执行 `analysis/se_metrics.py`。使用 `--full` 加入房间、可选配置、横移、人物过门和 4K 结果。使用 `--world` 加入原世界检查。使用 `--archive` 可单独读取原调查的历史 PNG，原报告及其源码哈希仍以 [历史 JSON](se-compare-26815036.json) 为准。
