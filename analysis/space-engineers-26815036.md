# df3d 为什么像积木，而 Space Engineers 的方块能像实物

2026-12-15 · 本机 Steam Build 26815036 · Godot 4.8 · 实时要塞视图

**实施更新**　第三节的五项改动已接入实时要塞。默认行为、独立开关、固定机位复测、房间对照和 4K 帧时见[实施与验收记录](fortress-finish-26815036.md)。下文的“原画面”“默认”和“试验”均指实施前的调查。旧图及原始统计仍保留，当前对照脚本直接调用产品代码，输出到 `.local/finish-check/`。

**先改黏土岩的上色、楼梯的额外提亮和外露棱边。地下大厅则先改光源和探针取样。** 在这个存档里，橙色来自覆盖绝大多数建筑的同一个材料条目。中午的墙顶和侧面已经有明暗差，但交界处缺少能接光的窄面。同一块石头被切成台阶后还会突然变亮。进入室内，满屋均匀的补光和人物自带的明暗分区会进一步削弱空间感。加密自然地形的体素采样不会改动这些路径。

## 先看同机位对照

以下都是 df3d 从本地录制重新绘制的原始 PNG。两组都使用 Forward+、晴天、13 时、66° 纵向视野和 0.93 固定曝光。右图只展示离线方案，产品默认行为保持原样。

| 室外原画面 | 黏土岩换色、取消额外提亮、局部倒角、增加石材变化 |
| --- | --- |
| ![楼梯原画面](../.local/se-audit/forward_plus-steps.png) | ![楼梯试验](../.local/se-audit/forward_plus-steps-finish.png) |
| 地下大厅原画面 | 沉浸模式加三盏测试灯、调色、同层探针插值、人物改受场景光 |
| ![大厅原画面](../.local/se-audit/forward_plus-hall.png) | ![大厅试验](../.local/se-audit/forward_plus-hall-shaded.png) |

室外请看台阶前缘、墙顶转折和草地交界。室内请看人物脚下、地板上的方形亮斑、右侧人物的肩背。试验图仍有整齐重复的砖缝、很直的墙角、夸张的角色比例和偏黑的大厅远端。三盏灯只为验证光照方向，存档中没有这三盏灯。

## 一、两款程序究竟在画什么

这次用 ILSpyCmd 9.1.0.7988 静态反编译本机的 `VRage.Render11.dll`、`VRage.Render.dll`、`Sandbox.Game.dll`，再核对随游戏安装的 HLSL、SBC、DDS 和本机图形配置。下列游戏侧相对路径都以 `D:\program\steam\steamapps\common\SpaceEngineers\Content` 为根。配置中环境遮蔽与后处理已开启。没有启动游戏抓 GPU 帧，也没有测得两款程序在同场景的画质分差。具体着色器变体、模组和世界覆盖项仍可能改变结果。

### 1. 人工建筑应当和装甲网格比较

在 `Data/CubeBlocks/CubeBlocks_Armor.sbc` 的 `LargeBlockArmorBlock` 定义里，六个面引用面板模型，图案参数为 4×2，另外启用了边件。`Data/Edges.sbc` 为横边、竖边和斜边指定独立模型。反编译的 `Sandbox.Game.Entities.Cube.MyCubeGridRenderCell` 中，`IsEdgeVisible` 会抵消相反法线、比较相接面的方向、颜色、皮肤与边件类型。`UpdateDirtyEdges` 只处理发生变化的边，`AddEdgeParts` 把通过筛选的边加入实例批次。大、小网格边件分别有 130 和 35 的可见距离参数。

所以一个大平面仍能通过窄边、节点和面板图案让人读出板厚、装配关系与尺寸。这个机制也说明为什么给每个格子都描一圈边会更像积木。

df3d 的人工墙、楼板和楼梯由 [terrain.gd](../scripts/terrain.gd) 的 `tile` 和 [stairs.gd](../scripts/stairs.gd) 发给 [batch.gd](../scripts/batch.gd)。本机缓存中墙和楼板各为 24 个顶点、12 个三角形，只有六组轴向法线。直梯有 108 个三角形，分成九级，踏步前缘仍是直角。连续密度场另走 [voxel.cpp](../native/voxel.cpp)。在此处将 8³ 提到 16³，墙与楼梯的三角形数量仍然不变。

还有一个容易漏掉的细节。这个机位看似墙顶的平面，很多是 Z=141 的墙上另铺的 Z=142 楼板。只给墙体网格增加倒角，会被上方楼板盖住。试验同时对楼板的外露边做了处理。

### 2. 工业表面与天然体素各有一套材质逻辑

| 本机反编译入口与文件 | 核对到的行为 | df3d 对应问题 |
| --- | --- | --- |
| `MyMaterialShaders.MapTechniqueToShaderMaterial`、`Shaders/Geometry/Materials/Standard/Pixel.hlsl` 与 `PixelUtilsMaterials.hlsli` | 标准材质分开取颜色和金属度、法线和光泽、扩展通道。换色有遮罩，部分变体会限制金属区域换色。法线长度参与 Toksvig 光泽修正。 | [voxel.gdshader](../shaders/voxel.gdshader) 已有多张 PBR 贴图，但 DF 材料覆盖为 1 时会用原色的单一亮度重新染色。原始 RGB 的局部色差丢失，粗糙度起伏被压小。 |
| `MyVoxelMaterials.Set / PrepareMaterialTiles`、`Shaders/Geometry/TriplanarSampling.hlsli`、`TriplanarMulti/Pixel.hlsl` | 天然体素区分顶面和侧面，准备三套纹理索引，最多混合三种材质。按距离过渡尺度和通道。非 LQ/MQ 分支还会用随机场混合两组偏移采样，低档走简化路径。 | 实时要塞中，巨石、碎石和树干已有三向混合，草有细节层。常规侧面仍根据主轴二选一。建筑主纹固定在世界坐标，常用频率 0.49，约每 2.04 格重复一次。 |
| `MyRenderScheduler.Done`、`MyScreenDecals`、`Shaders/Decals/Decals.hlsl` | 延迟贴花在光照合成前提交，可改颜色、法线、光泽等材质信息。 | 现有雕刻已会改法线、粗糙度与 AO，适合沿用这个做法表达局部磨损。雕刻中的太阳方向亮暗也写入了底色，室内侧光下要检查是否出现双重光向。 |

本机 `Data/VoxelMaterials_planetary.sbc` 有 43 条体素材质定义，其中 34 条显式填了第一远景级的侧面颜色贴图，33 条填了第二级。单看 Soil，近处、Far1 和 Far2 的颜色图都是 2048²，采样得到红通道的 P5–P95 分别为 83–146、93–141、98–122。远处仍能辨认地貌，同时局部反差逐步减弱。多个级别也会复用相同内容，不能把文件名不同理解成所有图都独立绘制。

另一例是 `Textures/Models/Cubes/armor/large_square_plate` 这组纹理。CM 与 NG 为 8192×4096，颜色图红通道 P5–P95 为 129–151，法线图里的光泽通道为 78–139，扩展图仅为 4×4 常量。这里有意义的是色彩很克制、光泽有变化。大图覆盖面板图案，不能据此要求每个 DF 格子换成 8K。光泽值也不能和 Godot 粗糙度逐值对抄。

### 3. 直射、遮蔽和环境反射怎样配合

- `VRage.Render11.GBufferResolve.MyGBufferResolver.DoWork` 先完成环境探针更新和级联阴影后处理，随后按开关在 SSAO、HBAO、白色遮蔽图间选择。反编译 `MySSAOSettings.Default.Enabled` 为关，`Data/Environment.sbc` 的 HBAO 为开，启用 G-buffer 法线、大小两档遮蔽与边缘保留模糊，阴影配置为六级。默认定义指向 HBAO 分支，两种 AO 不会同时叠加。
- `Shaders/GBuffer/GBuffer.hlsli` 取材质 AO 和屏幕 AO 中较小的可见度并保底。`Lighting/LightDir.hlsl` 分别调节直射和间接部分。`MyLightsRendering.RenderDirectionalEnvironmentLight` 绑定阴影、AO、近远环境立方体图和环境 BRDF 查找表。
- `MyEnvironmentProbe.UpdateCullQuery / FinalizeEnvProbes` 支持分帧更新、预过滤和混合近远环境图。`Lighting/EnvAmbient.hlsli` 按深度混合近远环境，反射方向和光泽决定镜面采样，漫反射按法线采更模糊的层级。金属、湿石和干砖会反射不同范围的环境。
- 核对 `Lighting/Brdf.hlsli` 的宏与两个实现函数后，普通直射高光走归一化 Blinn–Phong 形式，名叫 Oren–Nayar 的漫反射函数实际返回 Lambert。项目已有 Schlick GGX。为追求写实而先重写 BRDF 缺少依据。
- `MyRender11.DrawGameScene` 有自动测光和固定曝光两条路径。`MyEyeAdaptation` 使用 64 桶直方图。默认环境定义开启眼适应、中心加权，天空权重 0.25，亮暗适应速度不同。泛光之后由 `Postprocess/Tonemapping/Main.hlsl` 的 Hable 曲线压缩高光。默认环境的普通雾倍数为 0，行星另有大气散射路径。直接提高全局雾、泛光或饱和度都不能复现这些条件。

df3d 的 [lighting.gd](../scripts/lighting.gd) 已有 Filmic、四级太阳阴影、程序天空和局部盒投影反射探针，实时视图调用 `local_environment(focus,16)`。GL 是默认路径，额外的 [floor_contact.gdshader](../shaders/floor_contact.gdshader) 只在室内辅助灯可见时覆盖脚下很窄的地面带。Forward+ 增加屏幕空间遮蔽、间接光、反射、TAA 和体积雾等。固定曝光默认 0.93。画质档只能改善其中一部分问题。

## 二、固定机位实验

### 实验 A　为什么整座建筑都偏橙

[采集材质表](../scripts/materials.gd) 有砂岩、页岩和泥岩的色板，缺少 `CLAYSTONE`。本次回放中该材料编号为 3，归入普通石材，回退 sRGB 约为 (0.770, 0.418, 0.181)。最终快照 1,299 个 `CONSTRUCTION` 格中有 1,208 个使用它，约 93%。楼梯周边 X=80–105、Y=105–128、Z=141 的 179 个建造格全部使用它。这个占比只代表本次录制。

在 [df_material.gdshaderinc](../shaders/df_material.gdshaderinc) 和 [voxel.gdshader](../shaders/voxel.gdshader) 中，完整覆盖的干燥普通石材粗糙度为 `clamp(0.76 + 0.31 × (原值 − 0.65), 0.13, 0.98)`。从本机缓存直接解码 BC4 基础级后的结果如下。这是公式推算，屏幕还会受 mip、覆盖、天气和雕刻影响。

| 2048² 粗糙度图 | 原始 P5–P95 | 代入覆盖公式后 |
| --- | --- | --- |
| 11 号石板顶面 | 0.7882–0.9373 | 0.8029–0.8490 |
| 12 号砌石侧面 | 0.8235–0.9098 | 0.8138–0.8405 |

同材质还有另一层影响。`terrain.gd` 为墙面附加 1.14 倍增益，`stairs.gd` 常用 1.45 倍，部分残梯用 1.35 倍。值经 `batch.gd` 写入实例颜色参数，最终由 `c *= face.z` 乘到底色，光影计算前已经改变了明度。GL 与 Forward+ 在不同颜色空间使用这组系数，结果也不等价。

| Forward+ 试验，点击看原图 | 侧墙平均 HSV 饱和度 | 楼梯区平均显示亮度 Y′ | 可见变化 |
| --- | ---: | ---: | --- |
| [原画面](../.local/se-audit/forward_plus-steps.png) | 0.774 | 89.43 | 同色覆盖墙、台阶和石地 |
| [只关 SSAO](../.local/se-audit/forward_plus-steps-noao.png) | 0.775 | 93.19 | 内角浅了，整面橙色仍在 |
| [原画面只换黏土岩色板](../.local/se-audit/forward_plus-steps-palette.png) | 0.191 | 100.24 | 石材呈灰褐，梯级仍偏亮 |
| [再去掉墙和踏步增益](../.local/se-audit/forward_plus-steps-gain.png) | 0.191 | 84.67 | 同材质的明暗关系更一致 |
| [再给外露边倒角](../.local/se-audit/forward_plus-steps-edges.png) | 0.191 | 88.17 | 墙顶、踏步前缘有独立受光窄面 |
| [再加两种尺度的材质变化](../.local/se-audit/forward_plus-steps-finish.png) | 0.194 | 89.83 | 亮度接近起点，石面细节和棱边不同 |

同一楼梯区在 GL 下从 [125.01](../.local/se-audit/gl_compatibility-steps.png) 到 [121.45](../.local/se-audit/gl_compatibility-steps-finish.png)。只换色板时为 150.38，随后移除增益降到 112.90。室外试验色 `#998273` 用于分离变量，未作真实岩样标定。色板只覆盖 GPU 表，没有重算探针反照率。综合图不能用来证明任一单项的全部效果。

### 实验 B　为什么室内像展柜

[probes.gd](../scripts/probes.gd) 已实现 64×64×3 层局部探针和八轮传播。问题集中在最后的取样和补光。[surface.gdshaderinc](../shaders/surface.gdshaderinc) 将位置取整后只读一个探针。处于剖面以下时还会按天空可见度混入室内底光，GL 和 Forward+ 的系数分别为 0.36 和 0.51，法线方向调制很小。[interior_light.gd](../scripts/interior_light.gd) 另放一盏随眼睛水平移动的宽角灯，衰减参数为 0.06。两种照明都服务于地图可读性。

当前大厅镜头选中场景灯数量为 0。只关跟随灯后，地面仍有很大一部分亮度。切换沉浸模式同时改变补光和遮光规则，这个无灯房间几乎全黑。

| 大厅状态 | Forward+ 地面 Y′ | GL 地面 Y′ |
| --- | ---: | ---: |
| [默认查看](../.local/se-audit/forward_plus-hall.png) | 77.25 | 74.87 |
| [仅关跟随灯](../.local/se-audit/forward_plus-hall-nospot.png) | 53.22 | 43.12 |
| [无灯沉浸](../.local/se-audit/forward_plus-hall-immersive.png) | 0.00 | 0.00 |
| [沉浸加三盏定点测试灯](../.local/se-audit/forward_plus-hall-lit.png) | 48.33 | 53.90 |
| [再换黏土岩色板](../.local/se-audit/forward_plus-hall-stone.png) | 50.58 | 62.69 |
| [再对同层开阔处的探针插值](../.local/se-audit/forward_plus-hall-smooth.png) | 52.24 | 65.36 |

**定位到的实质性缺陷是光照会沿地格跳变。** 在相同的三盏测试灯和石材下，取大厅近处地板的 1,235 对预计跨格的相邻像素。仅加入同层插值后，Forward+ 跨格平均亮度差从 6.70 降到 3.54，格内从 3.53 变成 3.46。GL 跨格从 15.35 降到 6.05，格内从 5.66 变成 5.69。这说明可以在保留纹理细节的同时减弱方格。无灯且补光均匀时，这个问题没有同样突出。

试验只在四个邻点都是纯楼板、天空可见度一致时对 RGB 做双线性插值。亮度在门边和上下层的连续性还要另测。测试灯通过现有发光点选择和反弹路径注入，随后单独调节直射灯的范围、色温与能量，探针仍采用项目的固定暖色注入。它验证了场景相对位置和阴影方向，尚未完成能量校准。

### 实验 C　人物为什么仍像玩偶

[resident_trim.gdshader](../shaders/resident_trim.gdshader) 明确禁用镜面，明暗判定中 78% 来自视空间固定方向，同时有阈值分段、手绘轮廓和写入底色的高光，最后还有独立的 `light()`。因此转动镜头时，部分明暗会跟着镜头转。观察 [保留三渲二](../.local/se-audit/forward_plus-hall-smooth.png) 和 [改用场景光](../.local/se-audit/forward_plus-hall-shaded.png) 中右侧人物的头部和肩膀。后者保留脸部绘制、服饰纹样和原有网格，仍能看出人物风格。角色比例、脸部图案、发束和静态站姿需要另做美术决策。

## 三、建议的实现顺序

| 顺序 | 落点与建议 | 验收方式 |
| --- | --- | --- |
| 1 · 统一材料 | 在 `materials.gd` 加入黏土岩专色。按材质家族校准无专色岩石的饱和度，保留矿物和有色木材的辨识度。把调色限制在石材主体，保留砂浆、夹杂、孔隙的原色。将墙、直梯、折返梯及平台的额外提亮收回到 1 附近，选中反馈交给界面。 | 先复查本录制，再看花岗岩、石灰岩、铜、木材及无 ID 旧录制。相邻同材质面不再仅因物件种类而跳亮。新色板同时参与反弹光计算。 |
| 2 · 改外露边 | 由地格邻接和上下层覆盖生成四向边掩码，按形状、掩码、尺度缓存近景网格。先试墙顶和楼板 0.022 格、踏步前缘 0.014 格的一段倒角。相接平面保持连续，竖直外角与门洞再补。剖面切口单独标记。 | 对照 1、4、12 格距离及低角度侧光。跨区块接缝、直梯和折返梯不得露缝，碰撞和拾取不变。仅在投影宽度足够时保留窄面。 |
| 3 · 分开查看和观光 | 保留剖面辅助光。观光优先采用真实发光点、门窗与洞口方向，逐步收低均匀底光。无光源的封闭厅允许显式开启查看灯。若另设艺术布光，锚定建筑位置并标明来源。探针纹理增加遮挡有效性，先做同层四点取样，再按门、墙、楼板、斜坡连通性筛选并归一化。 | 固定镜头比较开门、关门、拆顶、下楼和绕柱。暗室不能靠穿墙漏光照亮，灯光边界不随镜头漂移。在相同测试区重新测跨格差与格内差。 |
| 4 · 分尺度处理 | 石墙保留砖缝相位，叠加约 6–12 格的低频风化和近景颗粒，通过同一遮罩调粗糙度、法线与少量颜色。自然地形另做分尺度采样，保持显式梯度和通道配准。湿润、凹陷、墙脚积尘按位置生成。 | 相机横移时纹理不游动，远处不闪，墙面无棋盘格。额外纹理读取优先限于近景，检查实际 GPU 帧时。 |
| 5 · 人物和环境 | 将手绘脸与场景受光解耦，给头发、布料、皮革和金属设置不同的反射响应。先调近景反射更新与暗室天空遮蔽，再考虑有限幅度眼适应和更远的环境反射。 | 同一角色从日照走入阴影，转镜头时高光方向合理。保留既有人物外观选项，检查金属是否仍像涂色塑料。 |

主视图可先用 `run.cmd --rendering-method forward_plus` 查看原有高画质档。这个命令不会启用本文试验。可参考 [GL 室外](../.local/se-audit/gl_compatibility-field.png) 与 [Forward+ 室外](../.local/se-audit/forward_plus-field.png) 来判断只换渲染器的收益。建议保留现有渲染架构和密度精度，先把上述第一至第三项做成可切换方案。切换后跑材料、体素、照明、楼层、观光和人物回归测试，再测 4K 连续移动的帧时和绘制批次。本次没有测性能，不能把静帧试验当作发布验收。

### 原始世界预览要另行判断

通过 `scripts/world.gd` 打开的原世界已有 [world.gdshader](../shaders/world.gdshader) 的距离曲线、细节层、建筑饰边及高度混合。[visibility.gdshaderinc](../shaders/visibility.gdshaderinc) 的局部反射回退还有表面缓存、粗糙度和距离门限。该路径没有使用上面的黏土岩重着色和楼梯增益。若主要观察这条路径，先用已有材质、法线、粗糙度和天空调试视图检查切换距离、场景反射和接地，再按相同机位开关各项。本文的回放统计只针对实时要塞。

## 四、复现与证据

- [离线渲染脚本](se_compare.gd) 读取匹配 SHA-256 的 `.local/engraving-live.bin`，不轮询实际游戏。固定载入 320 个区块，冻结植被风相位，预热 112 帧，各状态再渲染 32 帧。视野外没有加载全地图，远处地平线不作为比较依据。GL 14 张、Forward+ 15 张。两次基准捕获的三个室外测量框平均亮度差均小于 0.001。回放对 `hive` 和 `chain` 发出既有未映射警告。
- [统计脚本](se_metrics.py) 和 [本机结果](se-compare-26815036.json) 包含程序集哈希、测量时源码哈希、笔刷规模、材质计数、纹理抽样、测量矩形和各场景指标。Y′ 为 8 位输出按 0.2126、0.7152、0.0722 加权的显示值，不能等同于照度。HSV 饱和度只是偏色线索。室内地面按水平面与固定相机反投影估算，未校正雕刻起伏与时间抖动。DDS 按每八个像素取样，小于八像素的图全取样。
- 观测期间工作区的光照脚本有更新，已用更新后的版本重跑两套捕获。两轮报告指标一致，Forward+ 的 15 张 PNG 完全一致。GL 有 4 张大厅图出现少量像素变化，每通道最大偏差为 8 位值中的 1 级。结果文件记录复测版本。
- 游戏侧可用 `dotnet .local/se-audit/ilspy/tools/net8.0/any/ilspycmd.dll --disable-updatecheck -t VRage.Render11.GBufferResolve.MyGBufferResolver "D:\program\steam\steamapps\common\SpaceEngineers\Bin64\VRage.Render11.dll"` 复查 AO 分支。将类型和 DLL 换成上文相应条目即可复查其他路径。临时反编译文件、工具和截图保存在本机被忽略的 `.local/se-audit/`，不加入发布包。
- 试验脚本按该录制的坐标与笔刷尺寸生成临时网格，按当前着色器文本创建内存变体。修改源着色器或更换录制后需要重新检查这些位置。没有改动游戏、存档、项目默认入口或产品着色器。

以下为原始调查的机位命令，输出路径已改到新目录以保留历史结果。完整复测命令见[实施与验收记录](fortress-finish-26815036.md)。已有原始截图可用 `analysis/se_metrics.py --archive` 读取。统计需要 NumPy 和可读取 BC4、BC7 的 Pillow，省略 `--se` 可以只统计 df3d。

```powershell
$godot = 'D:\godot\Godot_v4.8-stable_win64_console.exe'
foreach ($renderer in 'gl_compatibility', 'forward_plus') {
    & $godot --windowed --resolution 1280x720 --audio-driver Dummy --rendering-method $renderer --fixed-fps 60 --script analysis/se_compare.gd
}
$python = "$env:USERPROFILE\.cache\codex-runtimes\codex-primary-runtime\dependencies\python\python.exe"
& $python analysis/se_metrics.py --se 'D:\program\steam\steamapps\common\SpaceEngineers' > .local/finish-check/measurements.json
```
