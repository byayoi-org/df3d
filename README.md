# df3d · 要塞透视

在 Godot 编辑器打开 [project.godot](project.godot)，按 F5 运行 [主场景](main.tscn)。地图、剖面、第一人称观光、灯光和界面都在同一个 Godot 场景里。项目使用 Forward+，一格要塞地形对应 3.2 米，DF 的 X、Y、Z 映射到 Godot 的 X、Z、Y。

## 启动

Linux 运行 `./run.sh`，Windows 运行 `run.cmd`。启动脚本编译采集器、体素生成器和 Godot 显存查询扩展。射线或时域计算着色器有变动时先由 Godot 导入资源，随后运行主场景。已用编辑器打开项目时，可用 `./run.sh -BuildOnly` 或 `run.cmd -BuildOnly` 编译工具和导入资源。可用环境变量 `GODOT` 和 `CXX` 指定 Godot 和 C++20 编译器。Linux 编译采集器需要 OpenSSL 开发文件，Windows 使用 MinGW-w64。

- [采集器](native/reader.cpp)通过匿名管道提供本机同一用户下的 Steam 53.17 要塞数据。它只读游戏进程，等待要塞地图时可以保持主场景打开。
- [体素生成器](native/voxel.cpp)接收本地密度笔刷和地形邻域，返回顶点、法线、材质和索引。Godot 负责上传网格和绘制。
- [显存查询](native/heap.cpp)由 Godot 作为 GDExtension 加载。它读取当前 Vulkan 设备的本地堆容量、进程预算和使用量。构建时由项目使用的 Godot 生成接口头文件，扩展和头文件只放在 `.local/bin`。窗口、输入、绘制和 GPU 资源分配都归 Godot。
- [资源准备](tools/prepare.py)使用本机安装与资料目录。可用 `ENSHROUDED_DIR`、`DFCN_DIR` 指定路径。首次运行缺少资源时，启动脚本会调用 Python 准备缓存。已有的模型、笔刷、材质和纹理从 `.local/library.json` 与 `.local/assets.bin` 加载。世界和场景资源保留在 `.local`，不随源码分发。

## 观光与剖面

左键选中地格，双击靠近。右键拖动转头，中键平移，滚轮缩放。WASD 移动，空格和 Ctrl 升降，Shift 加速。Page Up 和 Page Down 切层，C 切换单层，Tab 俯瞰地图，P 切换投影，H 回到要塞，N 在同格的居民、建筑、成品和地面物品间切换，F 跟随所选对象。没有选中对象时，F 跟随游戏视口。选中已揭示地面按 V 进入观光。目标区块尚在读取时保留原视图，按 Esc 可取消。观光中空格跳跃，左键查看准星处地物，V 或 Esc 返回。操作只改变查看器。

F1 隐藏界面，F2 切换砌筑构件，F3 切换环境灯具与空气效果，F4 切换剖面采光，F5 切换近景细节。L 开关查看灯，T 切换树冠，F11 切换全屏。命令行传给主场景的参数写在 Godot 的 `--` 后，例如 `./run.sh -- --hour=15 --weather=overcast`。

默认输出尺寸为 2560 × 1440，帧率上限 60 Hz。界面保持输出尺寸，3D 视图以 1080 行为起点，根据 Godot 返回的 GPU 用时调整渲染比例。`--scale=0.75` 可固定这一比例。

## 数据与渲染

[地形](scripts/terrain.gd)按 16×16 单层接收差量。连续体素共用邻域采样，按 8×8 分开提交。[砌体](scripts/buildings/masonry.gd)按墙根、转角、顶面、悬挑和真实支承装配，剖切不改变永久结构。[物件](scripts/objects.gd)按页保留原作编号、成品、摆放与数量。作品按已知题材和关系重绘，无法由记录恢复原始笔触。近处的岩面雕刻会改变网格和法线，远处沿用同一份图案。玻璃窗和宝石窗沿用体素窗框，按实际材料和房间环境表现透射与反射。

[连通与遮挡](scripts/rooms.gd)、[局部光场](scripts/probes.gd)和[空气](scripts/air.gd)使用已揭示地格和门状态。人工布置的灯具、植被细节与普通浮尘只属于画面。烟、雾、材料粉尘、气体和蒸气使用游戏提供的浓度记录。光照使用 Godot Forward+ 的阴影、屏幕空间反射、房间反射探针和体积雾。湿石、金属与水面还会沿反射方向查询相邻的已知格，采样命中面的材质颜色和局部光照。[空气交换](scripts/air_exchange.gd)只沿相通的格面更新日常空气，真实烟尘的格内总量由 DF 决定。

透视模式在设备支持时通过 [Godot 相机合成器](scripts/ray_lighting.gd)运行[硬件射线查询](shaders/fortress_rays.glsl)。[加速结构](scripts/ray_acceleration.gd)使用现有体素、建筑、家具、门扇和居民衣装的网格，提供间接光、到灯的可见性、反射与接触阴影。界面分开显示设备状态、已加入的场景实例和最近一帧异步读回的计数。设备缺少查询能力时仍使用 Godot 阴影、格网光场、屏幕空间效果和房间探针。

[静态阴影](scripts/shadow_pages.gd)按灯位和太阳方向保留深度。接收点申请 8×8 纹素的小块，门扇、舱盖和居民用当帧姿态参与遮挡。连续体素的射线命中读取笔刷混合权重和原作材料，家具读取模型涂色、贴图和覆盖率。直接灯的首段能量从表面接收的低频光中扣除，仍能向邻格反弹。天空、云和室外日照使用同一太阳方向。

[帧预算](scripts/frame_budget.gd)根据设备报告的预算、当前占用和已完成的 GPU 帧耗调整显示。显存不足时缩减远处细节、光追驻留和阴影图集，[纹理流送](scripts/resident_mips.gd)从本地原资源读取较小的 mip 链。界面显示显存占用及当前软上限。

[本地世界场景](scripts/world.gd)使用另行准备的选区与实体摆放数据。在已有选区缓存时可用 `./run.sh --script res://scripts/world.gd -- --cache=render` 浏览。数据来源与坐标说明见[资料说明](analysis/README.md)。
