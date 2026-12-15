# df3d 渲染实施与验收

对应[差距分析](rendering-gap-27234833.md)第六节。[实测数据 JSON](rendering-validation-27234833.json) 汇总几何、雾、亮度和流送结果。本机使用 Godot 4.8、Windows x64 和 RTX 5090，分别运行 OpenGL Compatibility 与 Vulkan Forward+。原有 `region.bin`、`region.json` 和审计基线保留。新绘制缓存、对照图及日志在 `.local` 内。

## 实现范围

| 目标 | 实现与取舍 |
| --- | --- |
| DF 样式 | [原生生成器](../native/voxel.cpp) 用独立的 32 位样式存储顶面、侧面、色调和地格变体。顶、侧各 5 位，色调和变体各 4 位，打包值可由 float 精确表示。地形 7 位材料命名空间仍留给原世界。保留单层 `scene` 用于回归。 |
| DF 接缝 | [实时区块](../scripts/terrain.gd) 提交下、中、上三张 18×18 快照。楼层间距 8 个采样，重叠处取密度较大的样本，同密度由上层拥有。只为当前层拥有的实心端点发面。显示范围外按空处理来封口，遮光读取切层前的区块。楼梯、人工建筑、门和地物继续用各自的实例几何。 |
| 原世界几何 | [表面提取](../native/voxel_surface.hpp) 保留特殊密度对平滑场的影响。源材料 ≥128 的内部端点交给[建筑占用分支](../tools/bake.py)，使用低四位非零判定占用，按 ID 减 128 寻址。跨页邻域消除共面，边界位区分转角和开口。屋顶、顶边、噪声、倒角使用绘制表驱动的着色近似。 |
| 地层和 PBR | [材质解表](../tools/render_tables.py) 区分烘焙掩码和绘制掩码，读取 222 层、499 组纹理以及 86 对建筑和 GI 记录。[CPU 烘焙](../tools/bake.py) 每顶点最多四层，每三角形最多十二层。以源顶点和三角形调色板为共享键。默认 Q8，另有次级权重高三位及三角形四位对照和 32 字节验证打包器。运行时用 Godot 顶点属性实现插值。 |
| 表面光照 | [世界材质](../shaders/world.gdshader) 按层读取方向映射、底色、法线、粗糙度、AO、细节、高度和发光。建筑另有金属度与反射率。[DF 材质](../shaders/voxel.gdshader) 分开投影并混合顶侧属性。位移作用在实际顶点，片元用位移后几何导数修正法线。可独立查看 CPU 碰撞位移。 |
| 局部照明 | [灯光](../scripts/main.gd) 按火、熔岩、炉具位置收集候选，结合距离、遮挡和上次选择排序。最多 24 盏，近处 GL 4 盏、Forward+ 8 盏投影。沉浸模式限制为有预算的灯。炉具是否燃烧由类别和建造阶段近似。 |
| 遮挡与反弹 | [实时探针](../scripts/probes.gd) 在焦点附近使用 64×64×3 的占用网格。考虑门、楼板、岩墙、树木、主要建筑及上层遮光。重建先丢弃旧值，再按六个方向传播八步。静态选区用粗网格采样占用、天空、建筑顶侧底 GI 颜色和发光，另可选 SDFGI。 |
| 雾与时间稳定性 | [公共环境](../scripts/lighting.gd) 按渲染器开启 SSAO、级联投影、接触阴影、SSR、天空回退、SSIL、TAA、泛光和曝光。大幅转向、跳转、切层、投影变化与网格替换使时域滤波暂时失效。体素值经世界映射和全局介质参数转换。Forward+ 用受光的 FogVolume，GL 用 32 步深度截断积分。 |
| 液体与天气 | [水面](../scripts/water.gd) 使用邻格平均深度和共享边，补岸线侧面，按深度控制吸收。熔岩使用发光材质。天气参数影响漫反射、粗糙度、雪层、云影与雾。透光树叶使用背光，散布沿用地图坐标种子，排除液体、坡面和直接受上层覆盖的草地。 |
| 流送 | DF 每次后台处理一份不可变快照，检查版本后上传，最远区块淘汰，上限 384 节。[原世界](../scripts/world_stream.gd) 从离线分级缓存按相机屏幕误差、页距离及迟滞调度，每帧至多上传一页。完整新层可用后统一切换地形、建筑和投影。近处最多 12 页额外细分。保护边界一格，按每个三角形有多少内部边生成过渡拓扑。 |

## 本机实测

- Python 23 项通过，含原有 14 项。独立校验通过 19,920 个压缩负载、17,038,589 列、2,644,838,274 个均匀砖和 85,120,455 个非均匀砖。Godot 校验通过 78 个模型、11 个密度笔刷、57,634 个样本、46 个 LOD0 物件和 2,398 张纹理。
- 原审计的远墙测试中，近墙 450 个顶点的位置和样式变化数均为 0。色调 6 的样式键为 6153，改为 0 后为 9。双层柱内部无水平封面，剖切后有上盖。额外验证了分块水位、异步旧结果丢弃、淘汰重载、清图与正交切换。
- 材料 86 的 45° 地表坡向因子为顶 0.5、侧 0.5、底 0。地下同角度由侧层 164 覆盖。主选区的 5 个建筑槽为 29、32、71、73、76。层级 6 的基础绘制页共 246,508 条地形顶点记录，475,904 个地形三角形，569,590 个建筑三角形。层烘焙未映射记录数为 0。分流后计数口径已变化。
- 主选区的局部雾样本 16,777,216 个均为零。96³ 对照区的 0、8、69 分别有 354,249、396,690、133,797 个。8 和 69 指向两条不同分区记录，本次使用相同介质。该区红色来自底色与发光，无雾时仍可见。
- [密室测试](../tests/lighting.gd) 使用固定曝光和镜头。取图像横向 40%–60%、纵向 60%–80% 区域缩到单像素后的显示亮度。下表数值不是物理照度。探针红通道从 0 到 77，测试执行 8 步传播，随后等待 10 个绘制帧采图。八步是传播上限，不能据此认定全场 GI 或时域抗锯齿已收敛。

| Forward+ 模式 | 关门 | 开门 | 实墙 | 挖开 | 再封 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 关闭投影 | 0.3641 | 0.4248 | 0.3641 | 0.4248 | 0.3641 |
| 投影与直射 | 0.0039 | 0.0895 | 0.0039 | 0.0943 | 0.0039 |
| 投影、直射与反弹 | 0.0227 | 0.2492 | 0.0227 | 0.2503 | 0.0227 |

[流送测试](../tests/streaming.gd) 以 3840×2160、Forward+、默认渲染比例运行 272 帧。镜头依次访问四个瓦片方向，强制经过 6、5、4、5、6 级，返回原地。总计 5 次整级发布和 48 次细分页替换。峰值 56 页，起点与终点均为 50 页，其中 2 页使用近景细分。Godot 报告的峰值视频内存为 1,926,395,264 字节。测量包含驱动和渲染器资源，无法直接归因于地形。帧间隔含等待，视口 CPU 计时仅覆盖渲染阶段。

| 指标（毫秒） | 中位数 | P95 |
| --- | ---: | ---: |
| 帧间隔 | 16.653 | 19.694 |
| 视口 CPU | 0.208 | 0.912 |
| 视口 GPU | 2.550 | 5.576 |
| 后台请求到主线程收取 | 15.500 | 19.161 |
| 主线程建网格与提交 | 0.856 | 4.365 |

## 复验

按[原报告第七节](rendering-gap-27234833.md#7-复验)设置 Python、依赖和本地游戏资源路径。已有 schema 5 时可以直接从原始块解表。首次读取全局雾配置时，导入同版本的介质参数和 169 条模型分片描述，按 GUID 分组保留。新建资源库时一并写入。

```powershell
.\run.cmd -BuildOnly
& $py -m unittest discover -s tests -v
& $py analysis/render_audit.py
.\.local\bin\voxel.exe validate .local\worlds.bin
& $py tools/render_region.py
& $py tools/render_region.py --output render-fog --box 9744 1568 9408 96 96 96
.\run.cmd --headless --script tests/voxels.gd
.\run.cmd --headless --script tests/import.gd
.\run.cmd --headless --script tests/camera.gd
.\run.cmd --headless --script tests/sections.gd
.\run.cmd --rendering-method forward_plus --script tests/lighting.gd
.\run.cmd --rendering-method forward_plus --script tests/lighting.gd -- --direct
.\run.cmd --rendering-method forward_plus --script tests/lighting.gd -- --no-shadows
.\run.cmd --rendering-method forward_plus --script tests/streaming.gd
.\run.cmd --rendering-method forward_plus --script scripts/world.gd -- --passes --name=region
.\run.cmd --rendering-method forward_plus --script scripts/world.gd -- --materials --center=5122,850,5065 --distance=24 --pitch=.47 --capture --name=region-near
.\run.cmd --rendering-method forward_plus --script scripts/world.gd -- --materials --cache=render-fog --capture --name=fog
```

`--passes` 向 `.local/preview` 输出几何、材质、主层、最大权重、法线、粗糙度、位移、缺失标记、相机距离、底色、地形和建筑。诊断图由调试着色输出，经过显示变换。相机位置由 `--center` 世界坐标、`--distance` 距离、`--yaw` 与 `--pitch` 弧度共同确定。使用 `--lod=0` 固定到选区最细一级，1、2 指向依次更粗的层。可用 `--no-fog`、`--no-displacement`、`--terrain-only` 和 `--buildings-only` 分离对照。

`tools/render_region.py` 支持 `--area auto|surface|underground`、`--quantized`、`--wide`、`--levels 1..7`、`--no-detail`、`--collision`。4³ 邻域最多保留 16 个候选，默认仍用 2³。不同实验用 `--output 目录名`，运行时用对应的 `--cache=目录名`。

## 适用边界

- 表面／地下由选区内列遮挡估算，重叠掩码按表序分配剩余权重。建筑几何采用体素占用和外露边推断。真实游戏的特殊变体、材质优先级、边界偏移与屋顶生成规则还没有同机位参考帧可供校准。
- 原世界先离线烘焙选区，再流送绘制页。默认三级，受源数据和选区大小限制。按每级 96 页、192 MiB 的预算向上回退，最粗层须能常驻。交接期间可同时保留两级。纹理按选区共享，选择原生 BC mip 尾部控制约 256 MiB 预算，切换选区释放。本路径未实现任意范围连续漫游、独立 GPU 砖树或逐纹理虚拟化。
- 实时探针采用有限范围的占用传播，静态场默认采用低分辨率采样。间接光、云层、液体、叶片和局部雾均为浏览器实现。雾模型描述保留供查验，渲染采用体素映射及 Y 偏移，没有叠加原引擎的全部独立雾模型体砖。未实现原引擎专用世界距离场、硬件光追或完整天气模拟。
- 预览用本机缓存和 DF 只读差量生成。未取得原游戏同机位缓冲，未验证像素一致性。不同渲染器之间的亮度、色彩和反射仍可见差异。测试覆盖本机样例，无法保证所有视角都没有跳变或漏光。
