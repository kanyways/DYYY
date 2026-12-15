// 修改移植自 DY778（https://github.com/jijiang2333/DY778），MIT License，Copyright (c) 2026 JiJiang778，详见 THIRD_PARTY_NOTICES.md。
#import <Foundation/Foundation.h>

/// 幂等安装操作确认 hook：类/方法/签名不匹配时自动跳过。
FOUNDATION_EXPORT void DYYYInstallConfirmationHooks(void);

/// 启动入口：首轮安装 + 1/3/10 秒重试 + 回前台重装，覆盖懒加载类。
FOUNDATION_EXPORT void DYYYStartConfirmationHooks(void);
