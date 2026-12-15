// 修改移植自 DY778（https://github.com/jijiang2333/DY778），MIT License，Copyright (c) 2026 JiJiang778，详见 THIRD_PARTY_NOTICES.md。
#ifndef DYYY_COMMENT_BRIDGE_POLICY_H
#define DYYY_COMMENT_BRIDGE_POLICY_H
#include <stdbool.h>
#include <stddef.h>
#include <string.h>

static inline bool DYYYCommentVerifiedVersion(const char *version) {
    return version && (!strcmp(version,"39.9.0") || !strcmp(version,"39.9"));
}
static inline bool DYYYCommentSlotValid(ptrdiff_t offset, size_t instanceSize,
                                         size_t fieldSize, size_t alignment) {
    return offset >= (ptrdiff_t)sizeof(void *) && alignment > 0 && fieldSize > 0 &&
           (size_t)offset % alignment == 0 && (size_t)offset <= instanceSize &&
           fieldSize <= instanceSize - (size_t)offset;
}
#endif
