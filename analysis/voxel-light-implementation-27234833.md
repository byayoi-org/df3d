# 体素光影实施与验收

2026-12-15 · Steam Build 27234833 · Godot 4.8 · 绘制缓存 v3

对应[原复核](voxel-light-review-27234833.md)第 5 节。保留世界解码器、等值面求交和三层要塞协议。原选区仍是第 6 级、起点 `(10112,1520,10112)`、范围 256³。本次没有更改游戏文件、存档、`region.json`、`region.bin` 或旧版 `render`。新绘制缓存位于 `.local/render-v3`。机器实测见[验收数据](voxel-light-validation-27234833.json)。

## 如何查看

本机可直接运行以下命令。第一条打开原世界，第二条打开实时要塞。

```powershell
.\run.cmd --rendering-method forward_plus --script scripts/world.gd -- --materials --center=5122,850,5065 --distance=24 --pitch=.47
.\run.cmd --rendering-method forward_plus -- --immersive
```

| 画面 | 本机 4K 抓图 |
| --- | --- |
| 建筑、坡边和植被 | [室外](../.local/preview/review-near.png) · [屋顶](../.local/preview/review-roof.png) · [法线](../.local/preview/review-normals.png) · [相机距离](../.local/preview/review-depth.png) |
| 室内和远景 | [室内](../.local/preview/review-under.png) · [远景](../.local/preview/review-far.png) |
| 天空遮挡 | [手工探针](../.local/preview/review-sky.png) · [SDFGI](../.local/preview/review-skygi.png) |
| 有效雾映射 | [初始状态](../.local/preview/review-fog.png) · [移除 69 对应区域](../.local/preview/review-removed.png) · [GL](../.local/preview/review-gl.png) |

以上链接指向本机忽略目录。M 增加了 10 天空、11 手工反弹、12 表面自发光三个视图。可用 `--view=10` 等参数直接进入。8 显示相机距离，经过显示变换。它适合检查轮廓，不能当作未处理的 GPU 深度缓冲。用 `--no-scatter` 隔离原始网格，用 `--no-reflections` 禁用局部反射探针。

## P0 区域和光照

- [雾映射](../tools/medium.py)在各原生层级读三格边界，低字节寻址，0 行保留。只有未移除的 Gameplay 行参与区域判定。缺雾世界、缺层或空表返回零。原生 [Surface](../native/voxel_surface.hpp) 从生成顶点的单元写入行号和有效等级。细分复用有来源的端点，区域选择不依赖屋顶高度。DF 仍按地格材质、特征和生态映射。
- 主区含边界 17,984,728 个样本全零，三档地形的 Underworld 记录均为 0。第 6 级有 246,508 条地形顶点记录、475,904 个地形三角形，未映射记录 0。雾区 8、69 均为等级 7，默认同属 Dangerous。静态耐受预设决定超出等级时是否改用 Deadly。移除标识 2534497180 后，活跃样本从 530,487 降为 396,690，最细级区域顶点从 9,967 降为 7,097。0 是保留的无移除标识。
- [要塞灯光](../scripts/main.gd)先准备遮挡，再按相机、观察中心、遮挡和上次名单排序。沉浸模式按 4 或 8 盏限制直射、阴影和探针。剖面模式保留最多 24 盏直射，阴影仍按原预算。切层会立即重新筛选。九灯的实际可见数、切层后可见数和种子数一致，隐藏灯注入为 0。
- [要塞探针](../scripts/probes.gd)保留直接天空通道，RGB 浮点传播八步。露天邻格开灯前、点亮、熄灭为 18、105、18，有顶盖为 0、105、2。末值包含从侧面传播的天空光，复算与清空重建一致。门关、门开、实墙、挖开、再封为 0、80、0、80。加入材质反弹后开门值从早期的 77 变为 80。
- 楼板、门、桥和上层墙的实体状态独立于剖面。四层楼板的投影代理中心实测 3.88。射线按穿格顺序检查楼板，遇到窗口、坡道时读取实际笔刷。单层补光不写入降水遮蔽。新建墙体的收边放在墙格内。开口、楼梯和通行尺度继续由 DF 决定。
- [世界可见度](../shaders/visibility.gdshaderinc)独立于间接光模式。4K 固定俯视的天空诊断图在手工探针和 SDFGI 下 RGB 平均绝对差为 0。这个测试检查天空输入，无法说明两种 GI 的照明一致。

## P1 几何、量化和间接光

[补充导入器](../tools/scene_assets.py)使用 KFC 摘要校验。读取 86 个槽、594 条规则、2,019 个模型的原生 LOD0 网格和材质。使用旧 schema 5 资产时可单独运行 `python tools/scene_assets.py` 补建约 572 MiB 的场景缓存。

[建筑生成](../tools/architecture.py)按 Roof 映射和邻近高度生成坡面、山墙和屋脊。破损面保留周边顶点，向内生成缺口并使用破损规则。根据材质边、内外角、支撑梁、邻接、密度、方向、限量、屋顶遮挡和首中末段选取模型。世界坐标决定变体，场景实例独立于 LOD 页，重复加载细分和父页不会重复放置。没有因为旁边存在普通地形就直接删除建筑面。主区第 6 级 573,408 个建筑三角形，基础网格以外共 78,494 个装饰和散布实例，包含 982 个支撑梁规则实例。单元测试检查轮廓、破损、法线绕序、跨页归属和简化边界。

[权重对照](../tools/strict_bake.py)保留默认高精度、原 `--quantized` 和单独的 `--wide`。新增 `--strict`，对烘焙实际读取的位域做打包和解包，按 62 展开八面体法线，次权重码 0、1、4、7 解为 0、36、145、255。逐层独立取整后按剩余量排名并回读四层，三角形独立取整为 36 个半字节。每个地形页附带 `.bin.tri32`。测试对比完整的 32 字节构造样本及 86 号材料的坡面与仰面。尚无原版运行时 GPU 输出做端到端字节比对。

Forward+ 材质数组在 1 GiB 预算内优先用 2048，GL 在 256 MiB 内优先用 1024。主区实际为 699,054,000 和 174,766,000 字节。高度按覆盖层过渡，阴影采用同一顶点位移。按层处理霜、积雪、湿润和积雪位移。CPU 碰撞位移与视觉位移互斥，`--collision` 加载相应三角碰撞体。

[间接光](../tools/radiance.py)将原始占用、天空、物件覆盖和有效雾状态存入细网格。主区 64³ 粗探针及 128³ 近表面网格分别追踪 126,624 和 46,696 个空点，每点 18 个方向。六轴首命中距离和材料写入 `hits.bin`，近表面另存 `near-hits.bin`。按细格检查连接路径，保留混合格中的开口。对照同一起点向上追踪，17 列中误判露天的 44 个点降为 0。该统计仅覆盖原复核定义的垂直射线。

命中点采样实际压缩底色、法线、金属度及发光 mip，分开积累天空反弹、方向响应和发光。材质自发光走 EMISSION，反弹走 IRRADIANCE。要塞使用本机材质底色和金属度末级 mip，更新有变化的格及其八步影响范围。红墙、白墙、金属和熄灯的同一邻格 RGB 分别为 (88,23,8)、(88,36,13)、(56,23,8)、(7,9,11)。最后一次只失效 371 个格。

## P2 体积、场景和连续移动

- 按 KFC 的 GUID 和分片号读取 94 个非空雾模型的间接表、包围和 6,507 个瓦片。按 BC5 的 16³ 采样和 15 格步长插值，用距离调制密度，用映射裁定覆盖和移除。垂直偏移裁切，重叠介质取较强消光。非空对照区采到 3 个瓦片，移除后为 2 个。移除前后均使用严格量化，差分同时包含区域材质、散布、体积与间接光变化。Forward+ 使用受光 FogVolume，GL 沿深度截断的 32 步光线计算遮光、太阳透射和局部灯入散射。
- [静态水体](../tools/water.py)读取独立的 WaterChunkResource、瓦片掩码、分辨率和多层水柱。主区提交 18,374 个水面四边形。流向由表面梯度估计，DF 使用相邻水深变化。着色器根据视线水程、场景深度、岸线、折射、焦散、反射和遮挡着色。树草、石块和局部灯采用原始层、坡度、湿度、遮挡和发光材质的确定性分布。
- [光学对照](../tests/optics.gd)用镜头背后的红板测试离屏反射，固定镜头下加入遮阳顶板测试雾。Forward+ 和 GL 均通过。Forward+ 中雾的中心红通道从 0.5961 降至 0.0275。固定两相风场、关闭 TAA 后，384×216 缩图中有 8,694 个像素至少一个通道变化超过 0.04。反射由可用的 SSR、局部盒投影探针和天空共同提供。
- [流送](../scripts/world_stream.gd)按屏幕误差在近景细分、基础页和内部简化页之间选择。混合精度页共享原始边界。跨原生采样级别时完整旧级负责回退，新级齐备后用六帧互补抖动过渡，几何与投影走相同路径。换页更新局部反射，保留未变化区域的全局历史。相机跳转、投影改变和雾状态替换仍可触发全局重置。
- RTX 5090、3840×2160、Forward+。连续飞行穿过 3 个原生级别，共 454 帧，帧间隔 P95 为 17.760 ms，Godot 显存统计峰值 2,771,642,016 字节，历史关闭 0 帧，回到起点仍为 50 页。分段跳转为 323 帧，P95 为 17.767 ms，历史关闭 10 帧。测量来自本机测试轨迹，不能推算其他设备性能。

## 增量编辑与复验

可用 `--publish` 写入独立版本目录并原子替换清单。浏览器加 `--watch` 后跟踪同一选区的新版本。编辑文件为 JSON 数组，`at` 是所选层绝对采样坐标，`word` 为无符号 16 位材料密度字，0 表示挖空。每次从原始世界重新叠加整份改动。对邻页边界和父级重新计算，按含边界的输入摘要复用未变页，并同步装饰、体积、碰撞和光照。96³ 对照区改动一个样本时复用 7 页中的 6 页。版本目录保留供旧读者使用，长期编辑会增加磁盘用量。

```powershell
& $py tools/render_region.py --output render-edit --box 9744 1568 9408 96 96 96 --publish
.\run.cmd --rendering-method forward_plus --script scripts/world.gd -- --cache=render-edit --watch --materials
# 在第二个终端用同样的 Python 环境发布更改
Set-Content .local/overlay.json '[{"at":[9776,1625,9440],"word":30668}]' -Encoding utf8
& $py tools/render_region.py --output render-edit --box 9744 1568 9408 96 96 96 --edits .local/overlay.json
```

复验需本机 schema 5 缓存、NumPy、Pillow 和 zstd。重建导出前先退出正在使用原生程序的旧浏览器。

```powershell
$env:ENSHROUDED_DIR = 'D:\program\steam\steamapps\common\Enshrouded'
$env:PYTHONPATH = "$pwd\.local\python;$pwd\tools"
$py = "$env:USERPROFILE\.cache\codex-runtimes\codex-primary-runtime\dependencies\python\python.exe"
$godot = 'D:\godot\Godot_v4.8-stable_win64_console.exe'
.\run.cmd -BuildOnly
& $py tools/render_region.py --publish
& $py tools/render_region.py --output render-fog-v3 --box 9744 1568 9408 96 96 96 --strict
& $py tools/render_region.py --output render-removed-v3 --box 9744 1568 9408 96 96 96 --remove 2534497180 --strict
& $py -m unittest discover -s tests -v
.\.local\bin\voxel.exe validate .local\worlds.bin
.\run.cmd --headless --script analysis/probe_audit.gd
.\run.cmd --headless --script tests/lighting.gd
& $py analysis/verify_voxel_light.py --godot $godot
```

验收脚本不传 `--godot` 时检查已有 v3 缓存、渲染日志和帧。旧的 `voxel_light_audit.py` 仍能针对保留的 v2 样本重现问题。原生校验器通过 19,920 个负载、17,038,589 列、2,644,838,274 个均匀砖和 85,120,455 个非均匀砖。33 项 Python 测试以及 Godot 导入、体素、相机、区块、灯光和 50 页加载检查通过。

## 验证边界

本次实现面向本机只读浏览和本地增量对照。规则匹配、坡面高度、雾模型坐标与距离通道、静态耐受、植被分布和水深转换依据资源结构及项目内对照实现，仍需同版本原游戏帧校准。没有读取玩家进度、模拟完整流体、构建独立 GPU 砖树或硬件光追管线。实时要塞为局部格网传播，原世界为有限射程的软件探针与运行时重照，遮挡代理无法涵盖所有细小物体。原世界编辑通过发布新快照生效，材质数组和光照场仍按选区重建。Godot 管理屏幕历史，项目无法直接逐像素修改其内部 TAA 历史。

本机没有同版本原游戏同机位的四张参考帧。将已对齐的 `near.png`、`under.png`、`fog.png`、`far.png` 放在同一目录后，可给验收脚本加 `--reference 目录` 做分项差分。相机参数保存在验收数据中，天气为晴天 13 点、视野 48°、曝光 0.93、内部比例 1。本次结果只能证明项目内行为和性能，无法给出原版还原百分比。
