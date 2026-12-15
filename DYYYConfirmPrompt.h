// 修改移植自 DY778（https://github.com/jijiang2333/DY778），MIT License，Copyright (c) 2026 JiJiang778，详见 THIRD_PARTY_NOTICES.md。
#import "DYYYConfirmCore.h"

@interface DYYYConfirmPrompt : UIView
+ (void)presentForAction:(DYYYConfirmActionType)action intent:(DYYYConfirmIntent)intent
                    name:(NSString *)name isComment:(BOOL)isComment
                decision:(void (^)(BOOL confirmed))decision;
+ (void)showStaleNotice;
@end
