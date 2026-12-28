# 项目技术规范启动页

本页只用于开工导航，详细规则保存在 [`CLAUDE-详细参考.md`](CLAUDE-详细参考.md)。

## 固定事实

- Godot 4.6.3，GDScript，Mobile 渲染器。
- 设计冲突以 [`游戏设计方向-L3D混合.md`](../01-设计与进度/游戏设计方向-L3D混合.md) 为准。
- 实现现状以已核实代码为准，文档不能替代代码证据。
- 记忆统一写入 `.workbuddy/memory/`，不要另建平行笔记体系。

## 开工读取顺序

1. `.workbuddy/memory/MEMORY.md`
2. `.workbuddy/memory/NEXT.md`
3. 按任务类型读取一个专题文档或 `CLAUDE-详细参考.md` 的对应章节
4. 只读取目标代码和相关测试，不扫描 `.workbuddy/tmp/` 全部历史文件

## 任务路由

| 任务 | 优先读取 |
|---|---|
| 战斗、角色、武器 | `docs/03-战斗与角色/` |
| 地图、导演、机关 | `docs/04-地图与导演/` |
| 联机、同步、房间 | `docs/05-联机/` |
| UI、输入、宽屏 | `docs/06-美术与界面/` |
| 工坊、编辑器、模组 | `docs/01-设计与进度/创意工坊与模组系统设计方案.md` |
| Godot 工程、导出、验证 | `CLAUDE-详细参考.md` 对应章节 |

## 修改与验证

- 修改前先 Read 目标文件，修改后至少运行目标模块的 L0/L1 检查。
- 批量 smoke 入口：`bash tools/batch_check.sh --changed`；完整回归仍可运行 `bash tools/batch_check.sh`。
- 跨模块、提交前或发布前再运行 L2 完整回归。
- Godot MCP 可用时优先使用，不可用时直接使用本地 Godot CLI 或文件操作。
- 不并行运行多个 Godot 命令。
- 导出配置、`project.godot`、`.import` 改动前关闭编辑器。

## 收工

- 修改会话追加当日日志，记录结果、验证命令和未完成项。
- 只读审查、咨询和状态查询可以不写日日志。
- 新的跨会话铁律写入 `MEMORY.md`，模块细节写入 `REFERENCE.md`。

## 详细规则入口

- [AI 记忆规约](AI记忆规约.md)
- [项目文档索引](../README.md)
- [详细技术参考](CLAUDE-详细参考.md)
