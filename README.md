# df3d · 要塞透视

在同一个 Godot Forward+ 场景里浏览本机要塞、查看剖面或进入第一人称观光。DF 的 X、Y、Z 对应 Godot 的 X、Z、Y，每格为 3.2 米。

## 启动

Linux 运行 `./run.sh`，Windows 运行 `run.cmd`。也可以用 Godot 打开 [project.godot](project.godot) 后按 F5。首次启动缺少要塞材质、场景扩展或采集器时，查看器会在后台调用启动脚本，构建完成后自动连接。

手动构建要塞时，Linux 运行 `./run.sh -BuildOnly`，Windows 运行 `run.cmd -BuildOnly`。更新原生代码后请先关闭使用扩展的 Godot 进程，再重新构建。

- 启动脚本调用 Godot、C++20 编译器和 Python 3。Linux 需要 OpenSSL 开发文件，Windows 使用 64 位 MinGW-w64。可用环境变量 `GODOT`、`CXX` 和 `PYTHON` 指定可执行文件。
- [资源编译器](tools/fortress_assets.py)需要 NumPy、Pillow 和本机已有的《雾锁王国》资源库 `.local/library.json`、`.local/assets.bin`。资源库须含体素笔刷、材质表和位移数据。编译器从项目同级的 `dfcn` 目录读取 `data/upstream/df-structures/df.d_basics.xml`，可用 `DFCN_DIR` 指定资料根目录。要塞运行时只加载编译出的 `.local/fortress.json` 和 `.local/fortress.bin`。请保留本机源文件，缺失笔刷或纹理时构建会报错。
- [采集器](native/reader.cpp)只读同一用户运行的 Steam 53.17 要塞进程，通过匿名管道交付地图和对象。可以先打开查看器，随后载入要塞存档。
- [场景扩展](native/scene_api.hpp)和[显存查询](native/heap.cpp)编译到同一份 GDExtension。启动脚本生成 Godot 接口头、编译本地工具并导入计算着色器。实时要塞的连续表面由扩展内部的工作线程生成。

## 观光与剖面

左键选中地格，双击靠近。右键拖动转头，中键平移，滚轮缩放。WASD 移动，空格和 Ctrl 升降，Shift 加速。Page Up 和 Page Down 切层，C 切换单层，Tab 俯瞰地图，P 切换投影，H 回到要塞，N 在同格的居民、建筑、成品和地面物品间切换，F 跟随所选对象。没有选中对象时，F 跟随游戏视口。选中已揭示地面按 V 进入观光。目标区块尚在读取时保留原视图，按 Esc 可取消。观光中空格跳跃，左键查看准星处地物，V 或 Esc 返回。操作只改变查看器。

F1 隐藏界面，F2 切换砌筑构件，F3 切换环境灯具与空气效果，F4 切换剖面采光，F5 切换近景细节。L 开关查看灯，T 切换树冠，F11 切换全屏。命令行传给主场景的参数写在 Godot 的 `--` 后，例如 `./run.sh -- --hour=15 --weather=overcast`。

默认输出尺寸为 2560 × 1440，帧率上限 60 Hz。界面保持输出尺寸，3D 视图以 1080 行为起点，根据 Godot 返回的 GPU 用时调整渲染比例。`--scale=0.75` 可固定这一比例。

## 数据与渲染

[场景编译器](native/scene.hpp)按完整批次接收 16×16 单层差量，分别维护四个 8×8 子区的已知边界、开口、表面和材质摘要。[区域索引](native/scene_space.hpp)按视锥、开口、落脚点和投影误差安排驻留。子区就绪后只撤销对应的[远景覆盖](scripts/overview.gd)。未揭示区域保持封闭。

[岩体](native/scene_surface.hpp)按曲率和镜头能分辨的误差细化。[体素笔刷](scripts/brushes.gd)提供土层、岩体、斜坡和石块密度场，以及楼梯、墙板等构件的网格。[砌体](scripts/buildings/masonry.gd)根据支承、开口、家具和雕刻边界装配。[原创建模](scripts/buildings/joinery.gd)与[物件](scripts/objects.gd)使用实际的宿主、摆放、品质、磨损和挂载关系。作品按已知题材重绘，记录没有保存原作笔触。

[常驻材质库](scripts/resident_mips.gd)按 1024 和 2048 两种原生分辨率加载 23 组基材。基色和法线保留完整压缩 mip 链，粗糙度和遮蔽按块配对。地表位移使用对应的原始高度场。家具另有 6 组部件纹理，分别表现顺纹、端纹、加工石面、织物、皮革和金属。实时要塞默认按完整光照帧测光，指定 `--exposure=数值` 后使用固定曝光。

[实例管理](native/scene_instances.hpp)按宿主编号和部件序号分配静态槽位，移动或撤走家具时只提交有变化的实例区间。门扇、活板门和随动挂件使用独立的关节变换，同步更新碰撞与遮挡。

[光照合成](scripts/optics.gd)在不透明绘制前生成深度层级、局部灯簇、静态和动态遮挡、间接光及体积积分。太阳使用引擎方向光和级联阴影。设备支持时，[硬件射线查询](scripts/ray_lighting.gd)补充探针、画外反射与近场遮挡。常规路径使用光栅阴影页、开口、格网光场和屏幕反射。

[空气](scripts/air.gd)保留已知烟、雾、粉尘、气体和蒸气读数，按需细分高浓度事件格。[通风](scripts/air_exchange.gd)只在连通的普通空气之间交换。天空绘制后保留无雾 HDR，再叠加剖面查看灯与相机路径散射。水和玻璃按各段透射和散射合成。透明绘制后进行稀疏测光，整幅画面的时域抗锯齿交给 Godot。

[帧预算](scripts/frame_budget.gd)按主线程、绘制提交、GPU 时间戳和设备显存余量分配工作。视图缩放只作用于 3D，固定比例时保留用户设定。60 Hz 为目标，实际速度与存档、视图和设备有关。

## 独立的本地世界浏览

[本地世界场景](scripts/world.gd)使用单独的选区与实体摆放数据。[资源准备工具](tools/prepare.py)读取 `ENSHROUDED_DIR` 指定的本机安装，更新共享库中的世界数据和材质。更新会保留已有的体素笔刷，首次生成世界数据时不会创建要塞所需的笔刷。已有选区缓存时可用 `./run.sh --script res://scripts/world.gd -- --cache=render` 浏览。启动该场景时会编译独立的体素工具。单独使用依赖该工具的 Python 脚本前，可运行 `./run.sh -BuildOnly world` 或 `run.cmd -BuildOnly world`。数据来源与坐标说明见[资料说明](analysis/README.md)。
