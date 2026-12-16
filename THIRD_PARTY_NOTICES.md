# Third-Party Notices

## DY778 — 操作确认（action confirmation）

以下文件修改移植自 [DY778](https://github.com/jijiang2333/DY778) 的 action-confirmation 部分：

- `DYYYConfirmCore.h` / `DYYYConfirmCore.m`
- `DYYYConfirmPrompt.h` / `DYYYConfirmPrompt.m`
- `DYYYConfirmHooks.h` / `DYYYConfirmHooks.m` / `DYYYConfirmHookList.h`
- `DYYYCommentBridge.h` / `DYYYCommentBridge.m` / `DYYYCommentBridgePolicy.h`

MIT License

Copyright (c) 2026 JiJiang778

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

## DY778 — 消息防撤回（行为参考，独立重写）

`DYYYRecallCore.h` / `DYYYRecallCore.m`、`DYYYRecallStore.h` / `DYYYRecallStore.m`、
`DYYYRecallHooks.m` 为独立重写实现，行为参考
[DY778](https://github.com/jijiang2333/DY778) 的“消息防撤回”设计，未直接复制其源码。
